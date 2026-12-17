"""Import complete US daily bars. Run with /usr/bin/python3 daily_update.py."""
import datetime as dt
import json
import math
import re
import sqlite3
import sys
import time
import urllib.error
import urllib.request
from contextlib import closing
from zoneinfo import ZoneInfo

from history import DATABASE, SCHEMA

NY = ZoneInfo("America/New_York")
SOURCE = "Yahoo Finance"


def cutoff(now):
    local = now.astimezone(NY)
    # Allow time for quotes to settle, even on shortened sessions.
    day = local.date()
    if local.hour < 18:
        day -= dt.timedelta(days=1)
    while day.weekday() > 4:
        day -= dt.timedelta(days=1)
    return day


def download(symbol, start, end):
    def epoch(day):
        return int(dt.datetime.combine(day, dt.time(), NY).timestamp())
    return request_chart(symbol, f"interval=1d&period1={epoch(start)}&period2={epoch(end + dt.timedelta(days=1))}&includePrePost=false")


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def fetch_chart(url,timeout):
    req=urllib.request.Request(url, headers={"User-Agent":"MarketOrbit/1.0 (macOS)","Accept":"application/json"})
    with urllib.request.build_opener(NoRedirect()).open(req,timeout=timeout) as response:
        if response.status!=200 or response.geturl()!=url:
            raise ValueError("Unexpected HTTP response")
        raw=response.read(4_194_305)
        if len(raw)>4_194_304:
            raise ValueError("Oversized market response")
        data=json.loads(raw)
        chart = data.get("chart") if isinstance(data,dict) else None
        if not isinstance(chart,dict):
            raise ValueError("Invalid market response")
        for obj in (data,chart):
            if (obj.get("error") is not None or obj.get("success",True) is not True
                    or any(str(obj[k]).upper() not in ("200","OK","SUCCESS")
                           for k in ("code","status","statusCode") if k in obj)):
                raise ValueError("Market request rejected")
        result=chart.get("result")
        if not isinstance(result,list) or len(result)!=1 or not isinstance(result[0],dict):
            raise ValueError("Invalid market result")
        return data


def request_chart(symbol, query):
    if not re.fullmatch("[A-Z]{1,5}", symbol) or re.fullmatch("SIM[A-Z]{2}",symbol):
        raise ValueError("Unexpected symbol in stock_daily")
    if query != "range=5d&interval=1h&includePrePost=false":
        periods=re.fullmatch(r"interval=1d&period1=([0-9]{1,11})&period2=([0-9]{1,11})&includePrePost=false",query)
        if not periods or int(periods[1])>=int(periods[2]):
            raise ValueError("Invalid chart query")
    url = f"https://query1.finance.yahoo.com/v8/finance/chart/{symbol}?{query}"
    return fetch_chart(url,12)


def bars(payload, symbol, start, end):
    chart = payload["chart"]
    if chart.get("error") or not chart.get("result"):
        raise ValueError(f"{symbol} has no price history")
    result = chart["result"][0]
    meta = result["meta"]
    if (meta.get("symbol") != symbol or meta.get("currency") != "USD"
            or meta.get("exchangeTimezoneName") != NY.key or meta.get("dataGranularity") != "1d"):
        raise ValueError(f"{symbol} has mismatched market data")
    stamps = result.get("timestamp") or []
    prices = result["indicators"]["quote"][0].get("close") or []
    if len(prices) != len(stamps):
        raise ValueError(f"{symbol} has incomplete price data")
    rows = {}
    for stamp, price in zip(stamps, prices):
        if type(stamp) is not int or stamp<=0:
            raise ValueError("Invalid daily timestamp")
        day = dt.datetime.fromtimestamp(stamp, NY).date()
        if day < start or day > end:
            continue
        if (day.weekday() > 4 or day in rows or type(price) not in (float, int)
                or not math.isfinite(price) or price <= 0):
            raise ValueError(f"{symbol} has an invalid closing bar for {day}")
        if round(price,6)<=0:
            raise ValueError("Invalid rounded price")
        rows[day] = round(price, 6)
    return rows


def update(database=DATABASE, now=None, fetch=download):
    end = cutoff(now or dt.datetime.now(NY))
    with closing(sqlite3.connect(database.as_uri() + "?mode=rw", uri=True, timeout=15)) as db:
        db.executescript(SCHEMA)
        latest = db.execute("SELECT max(trade_date) FROM stock_daily").fetchone()[0]
        if not latest:
            raise ValueError("No existing price history")
        symbols = [s for s, in db.execute("SELECT DISTINCT symbol FROM stock_daily ORDER BY 1")]
        start = dt.date.fromisoformat(latest) + dt.timedelta(days=1)
        if start > end:
            return f"History through {latest}"
        # Include the last stored day as an anchor. No existing closes are replaced.
        anchor = dt.date.fromisoformat(latest)
        records = {}
        for symbol in symbols:
            if records and fetch is download:
                time.sleep(0.35)
            series = bars(fetch(symbol, anchor, end), symbol, anchor, end)
            if anchor not in series:
                raise ValueError(f"{symbol} history does not cover {latest}")
            del series[anchor]
            records[symbol] = series
        days = sorted(set().union(*(set(series) for series in records.values())))
        if not days:
            return f"No new bars · through {latest}"
        # Never advance past an incomplete session. The next run retries it.
        added = 0
        with db:
            db.execute("BEGIN IMMEDIATE")
            if db.execute("SELECT max(trade_date) FROM stock_daily").fetchone()[0] != latest:
                return "History changed during download · retry"
            for day in days:
                if not all(day in series for series in records.values()):
                    break
                db.executemany("INSERT INTO stock_daily(symbol,trade_date,close) VALUES (?,?,?)",
                               [(s, day.isoformat(), records[s][day]) for s in symbols])
                db.execute("INSERT INTO stock_daily_imports(trade_date,source,symbol_count) VALUES (?,?,?)",
                           (day.isoformat(), SOURCE, len(symbols)))
                added += 1
        if added < len(days):
            raise ValueError(f"Incomplete {days[added]} · {added} days saved · will retry")
        return f"{added} sessions saved · {len(symbols)} stocks · {days[-1]}"


def run(sync):
    try:
        print(sync())
    except urllib.error.HTTPError as exc:
        sys.exit(f"Yahoo Finance HTTP {exc.code} · will retry")
    except (urllib.error.URLError, TimeoutError, ConnectionError) as exc:
        sys.exit("Yahoo Finance unreachable · will retry")
    except (KeyError, TypeError, IndexError, AttributeError, json.JSONDecodeError, OverflowError, RecursionError):
        sys.exit("Unexpected Yahoo Finance data · will retry")
    except (ValueError, sqlite3.Error, OSError) as exc:
        sys.exit(str(exc))


if __name__ == "__main__":
    run(update)
