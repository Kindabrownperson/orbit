"""Cache local-session index points without converting them to USD."""
import csv
from pathlib import Path
import datetime as dt
import json
import math
import sqlite3
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from contextlib import closing
from zoneinfo import ZoneInfo

from daily_update import DATABASE, SCHEMA, SOURCE, fetch_chart
from output_guard import check_bar

MARKETS = [
    ("New York","NYSE Composite","^NYA","America/New_York"),
    ("New York","S&P 500","^GSPC","America/New_York"),
    ("New York","Nasdaq Composite","^IXIC","America/New_York"),
    ("London","FTSE 100","^FTSE","Europe/London"),
    ("Hong Kong","Hang Seng","^HSI","Asia/Hong_Kong"),
    ("Singapore","Straits Times","^STI","Asia/Singapore"),
    ("Tokyo","Nikkei 225","^N225","Asia/Tokyo"),
    ("Dubai","DFM General","DFMGI.AE","Asia/Dubai"),
    ("Mumbai","BSE Sensex","^BSESN","Asia/Kolkata"),
    ("Shanghai","Shanghai Composite","000001.SS","Asia/Shanghai"),
    ("Seoul","KOSPI","^KS11","Asia/Seoul"),
    ("Sydney","ASX 200","^AXJO","Australia/Sydney"),
    ("Frankfurt","DAX","^GDAXI","Europe/Berlin"),
    ("Paris","CAC 40","^FCHI","Europe/Paris"),
    ("Toronto","S&P/TSX Composite","^GSPTSE","America/Toronto"),
    ("São Paulo","Bovespa","^BVSP","America/Sao_Paulo"),
]


with Path(__file__).with_name("world_stocks.csv").open(encoding="utf-8") as catalog:
    STOCKS={row["symbol"]:row for row in csv.DictReader(catalog)}
ZONES={city:zone for city,_,_,zone in MARKETS}
EQUITIES=[(r["city"],r["company"],r["symbol"],ZONES[r["city"]]) for r in STOCKS.values()]


def download(symbol, interval, explicit=False):
    import re
    if (symbol not in {item[2] for item in MARKETS+EQUITIES}
            or not re.fullmatch(r"\^?[A-Z0-9]{1,16}(?:\.[A-Z]{1,3})?",symbol)
            or interval not in ("1d","1h")):
        raise ValueError("Invalid market request")
    span = "5d" if interval == "1h" else "1mo"
    period = "range="+span
    if explicit:
        end = int(time.time())
        period = f"period1={end-86400*(12 if interval=='1h' else 30)}&period2={end}"
    url = ("https://query1.finance.yahoo.com/v8/finance/chart/"
           + urllib.parse.quote(symbol,safe="") + f"?interval={interval}&{period}&includePrePost=false")
    return fetch_chart(url,8)


def parse(payload, symbol, interval, zone, now):
    result = payload["chart"].get("result")
    if payload["chart"].get("error") or not result:
        raise ValueError("Series unavailable")
    data = result[0]
    meta = data["meta"]
    valid = ("1h","60m") if interval == "1h" else ("1d",)
    if meta["symbol"] != symbol or meta["dataGranularity"] not in valid:
        raise ValueError("Series mismatch")
    if symbol in STOCKS and meta.get("currency") != STOCKS[symbol]["currency"]:
        raise ValueError("Wrong quote currency")
    local = ZoneInfo(zone)
    stamps = data["timestamp"]
    quote = data["indicators"]["quote"][0]
    if len(stamps) != len(quote["close"]):
        raise ValueError("Incomplete series")
    rows = {}
    for i,t in enumerate(stamps):
        c = quote["close"][i]
        if c is None:
            continue
        if not (type(t) is int and 0<t<=now+5 and type(c) in (int,float) and math.isfinite(c) and c>0):
            raise ValueError("Bad index observation")
        moment = dt.datetime.fromtimestamp(t,local)
        day = moment.date()
        # A daily timestamp can move during the session. Keep one row per local date.
        if interval == "1d":
            t = int(dt.datetime.combine(day,dt.time(),local).timestamp())
        extras = []
        for key in ("open","high","low","volume"):
            fields = quote.get(key) or []
            v = fields[i] if len(fields)>i else None
            extras.append(v)
        # Yahoo can append a flat snapshot at the closing bell or midway into a bar.
        if (interval=="1h" and i>0 and t-stamps[i-1]<3600 and
                extras[:3]==[c,c,c] and not extras[3]):
            continue
        check_bar(*extras[:3],c,extras[3])
        if t in rows:
            raise ValueError("Duplicate bar")
        rows[t]=(symbol,interval,t,day.isoformat(),zone,c,*extras,SOURCE)
    if not rows:
        raise ValueError("No index observations")
    return rows.values()


def refresh(db, fetch=download, universe=MARKETS):
    errors = {}
    for city,name,symbol,zone in universe:
        for interval in ("1h","1d"):
            try:
                payload=fetch(symbol,interval)
                rows=parse(payload,symbol,interval,zone,time.time())
                if fetch is download and len({r[3] for r in rows})<5:
                    try:
                        more=parse(download(symbol,interval,explicit=True),symbol,interval,zone,time.time())
                        if len({r[3] for r in more}) > len({r[3] for r in rows}):
                            rows=more
                    except (urllib.error.URLError,TimeoutError,ValueError,KeyError,IndexError,TypeError):
                        pass
                if symbol in STOCKS:
                    with db:
                        db.executemany("""INSERT INTO world_stock_bars
                            (symbol,interval,epoch,session,timezone,close,open,high,low,volume,source,currency)
                            VALUES(?,?,?,?,?,?,?,?,?,?,?,?)
                            ON CONFLICT(symbol,interval,epoch) DO UPDATE SET close=excluded.close,
                            open=excluded.open,high=excluded.high,low=excluded.low,volume=excluded.volume,
                            currency=excluded.currency""",[r+(STOCKS[symbol]["currency"],) for r in rows])
                else:
                    with db:
                        db.executemany("""INSERT INTO market_index_bars
                        (symbol,interval,epoch,session,timezone,close,open,high,low,volume,source)
                        VALUES(?,?,?,?,?,?,?,?,?,?,?)
                        ON CONFLICT(symbol,interval,epoch) DO UPDATE SET
                        close=excluded.close,open=excluded.open,high=excluded.high,low=excluded.low,
                        volume=excluded.volume""",rows)
            except urllib.error.HTTPError as exc:
                if exc.code in (429,401,403):
                    return errors, "Refresh paused · showing saved data"
                errors[symbol]=f"{interval} unavailable"
            except (TimeoutError,ConnectionError):
                errors[symbol]=f"{interval} timed out"
            except urllib.error.URLError:
                return errors,"Offline · showing saved data"
            except (ValueError,KeyError,IndexError,TypeError,OverflowError,AttributeError,OSError):
                errors[symbol]=f"{interval} unavailable"
            if fetch is download:
                time.sleep(0.4)
    return errors,""


def snapshot(db,errors=None,notice="",universe=MARKETS):
    markets=[]
    for city,name,symbol,zone in universe:
        stock=STOCKS.get(symbol,{})
        table="world_stock_bars" if stock else "market_index_bars"
        def points(interval):
            records=db.execute(f"""SELECT epoch,close,session FROM {table} a
                WHERE symbol=? AND interval=? AND NOT (
                    interval='1h' AND open=close AND high=close AND low=close AND ifnull(volume,0)=0
                    AND EXISTS (SELECT 1 FROM {table} b WHERE b.symbol=a.symbol
                    AND b.interval='1h' AND b.epoch BETWEEN a.epoch-3599 AND a.epoch-1))
                AND session IN (
                SELECT DISTINCT session FROM {table} WHERE symbol=? AND interval=?
                ORDER BY session DESC LIMIT 5) ORDER BY epoch""",(symbol,interval,symbol,interval))
            return [dict(t=t,p=c,date=day) for t,c,day in records]
        hours,days=points("1h"),points("1d")
        sessions=len({p["date"] for p in hours})
        problem=(errors or {}).get(symbol,"")
        if not problem and (sessions<5 or len(days)<5):
            problem=f"Partial coverage · {sessions}/5 hourly sessions · {len(days)}/5 daily values"
        markets.append(dict(city=city,name=name,symbol=symbol,zone=zone,hours=hours,
                            days=days,error=problem,sector=stock.get("sector",""),
                            exchange=stock.get("exchange",""),unit=stock.get("currency","pts")))
    return dict(markets=markets,notice=notice)


def main(database=DATABASE, cached=False, stocks=False):
    universe=MARKETS+EQUITIES if stocks else MARKETS
    with closing(sqlite3.connect(database.as_uri()+"?mode=rw",uri=True,timeout=15)) as db:
        db.executescript(SCHEMA)
        errors,notice=({}, "Saved data") if cached else refresh(db,universe=universe)
        return snapshot(db,errors,notice,universe)


if __name__=="__main__":
    print(json.dumps(main(cached="--cached" in sys.argv,stocks="--stocks" in sys.argv),allow_nan=False))
