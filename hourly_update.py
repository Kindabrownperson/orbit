"""Cache Yahoo Finance regular-session hourly OHLCV for Market Orbit."""
import datetime as dt
import math
import sqlite3
import time
from contextlib import closing

from daily_update import DATABASE, NY, SCHEMA, SOURCE, request_chart, run


def download(symbol):
    return request_chart(symbol, "range=5d&interval=1h&includePrePost=false")


def hourly_rows(payload, symbol, now):
    chart = payload["chart"]
    if chart.get("error") or not chart.get("result"):
        raise ValueError(f"No hourly series for {symbol}")
    series = chart["result"][0]
    meta = series["meta"]
    if (meta["symbol"] != symbol or meta["currency"] != "USD" or
            meta["exchangeTimezoneName"] != NY.key or meta["dataGranularity"] not in ("60m","1h")):
        raise ValueError(f"Wrong hourly series for {symbol}")
    stamps = series["timestamp"]
    prices = series["indicators"]["quote"][0]
    fields = ("open","high","low","close","volume")
    if not stamps or any(len(prices[f]) != len(stamps) for f in fields):
        raise ValueError(f"Incomplete hourly series for {symbol}")
    periods = meta.get("tradingPeriods") or []
    if isinstance(periods,dict):
        periods = periods.get("regular",[])
    sessions = {p["start"]:p["end"] for group in periods for p in group}
    rows = {}
    for i,stamp in enumerate(stamps):
        if type(stamp) is not int or stamp<=0:
            raise ValueError("Invalid hourly timestamp")
        local = dt.datetime.fromtimestamp(stamp, NY)
        opening = int(local.replace(hour=9,minute=30,second=0,microsecond=0).timestamp())
        closing_time = sessions.get(opening, opening+23400)
        # Yahoo may append a live tick at an irregular time after its last candle.
        if (local.weekday()>4 or not opening <= stamp < closing_time
                or (stamp-opening)%3600 or stamp > now.timestamp()):
            continue
        end = min(stamp+3600,closing_time)
        if end > now.timestamp():
            continue
        o,h,l,c,v = (prices[f][i] for f in fields)
        if all(p is None for p in (o,h,l,c)):
            continue
        if (stamp in rows or not all(type(p) in (int,float) and math.isfinite(p) and p>0
                for p in (o,h,l,c)) or h<max(o,c) or l>min(o,c)
                or (v is not None and (type(v) is not int or v<0))):
            raise ValueError(f"Invalid hourly bar for {symbol}")
        rows[stamp] = (symbol,stamp,end,local.date().isoformat(),local.strftime("%Y-%m-%d %H:%M"),
                       o,h,l,c,v,SOURCE)
    if not rows:
        raise ValueError(f"No completed hourly bars for {symbol}")
    return rows.values()


def update(database=DATABASE, now=None, fetch=download):
    now = now or dt.datetime.now(NY)
    with closing(sqlite3.connect(database.as_uri()+"?mode=rw", uri=True, timeout=15)) as db:
        db.executescript(SCHEMA)
        symbols = [s for s, in db.execute("SELECT DISTINCT symbol FROM stock_daily ORDER BY 1")]
        if not symbols:
            raise ValueError("No stocks to import")
        rows = []
        for symbol in symbols:
            if rows and fetch is download:
                time.sleep(0.4)
            rows.extend(hourly_rows(fetch(symbol),symbol,now))
        # Never publish an incomplete cross-section to the ranking graph.
        counts={}
        for row in rows:
            counts.setdefault(row[1],set()).add(row[0])
        rows=[row for row in rows if len(counts[row[1]])==len(symbols)]
        if not rows:
            raise ValueError("No complete hourly snapshot")
        with db:
            db.executemany("""INSERT INTO stock_hourly
                (symbol,start_epoch,end_epoch,trade_date,start_et,open,high,low,close,volume,source)
                VALUES (?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(symbol,start_epoch) DO UPDATE SET
                end_epoch=excluded.end_epoch,open=excluded.open,high=excluded.high,
                low=excluded.low,close=excluded.close,volume=excluded.volume,source=excluded.source""",rows)
        return f"Yahoo · {len(symbols)} stocks · {len(rows)} bars"


if __name__ == "__main__":
    run(update)
