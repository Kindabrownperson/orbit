"""Validation at the boundary between local data and portable reports."""
import math
import re
from collections import defaultdict
from datetime import date, datetime
from zoneinfo import ZoneInfo


class OutputBlocked(ValueError):
    """Safe to display. Never put credentials or provider payloads here."""


def require(condition, reason):
    if not condition:
        raise OutputBlocked("Output blocked · " + reason)


def number(value, positive=False):
    return type(value) in (float,int) and math.isfinite(value) and (not positive or value>0)


def plain(text):
    require(isinstance(text,str) and text.strip() and text.lstrip()[0] not in "=+-@" and
            all(c.isprintable() for c in text),"Unsafe or empty label")


def check_bar(o,h,l,c,v):
    require(all(number(x,True) for x in (o,h,l,c)) and l<=min(o,c)<=max(o,c)<=h,
            "Invalid price range")
    require(v is None or (type(v) is int and 0<=v<=2**63-1),"Invalid volume")


def check_series(series, now_local):
    previous=None
    for stamp,price in series:
        require(number(price,True),"Invalid price")
        try:
            moment=datetime.fromisoformat(stamp)
        except (ValueError,TypeError):
            raise OutputBlocked("Output blocked · Invalid observation time") from None
        require(moment.tzinfo is None and moment<=now_local,"Invalid or future observation")
        require(previous is None or previous<moment,"Duplicate or out-of-order observation")
        previous=moment


def check_snapshot(db):
    """Validate a frozen snapshot. Historical observations retain their actual dates."""
    require(db.execute("PRAGMA quick_check").fetchall()==[("ok",)],"Database integrity")
    require(db.execute("PRAGMA foreign_key_check").fetchone() is None,"Broken references")
    now=datetime.now(ZoneInfo("America/New_York"))
    stocks={}
    dates=defaultdict(set)
    for symbol,stamp,price,name in db.execute("""SELECT symbol,trade_date,close,company_name
            FROM stock_daily LEFT JOIN stock_companies USING(symbol)"""):
        require(re.fullmatch("[A-Z]{1,5}",symbol) and not re.fullmatch("SIM[A-Z]{2}",symbol),
                "Invalid or simulated symbol")
        plain(name)
        require(number(price,True),"Invalid daily close for "+symbol)
        try:
            day=date.fromisoformat(stamp)
        except (ValueError,TypeError):
            raise OutputBlocked("Output blocked · Invalid daily session") from None
        require(day<=now.date() and day.weekday()<5,"Future or weekend session")
        dates[stamp].add(symbol)
        stocks[symbol]=name
    require(set(stocks)=={s for s, in db.execute("SELECT symbol FROM stock_companies")},
            "Stock catalogue and prices disagree")
    require(len(stocks)>=2 and len(dates)>=2 and all(group==stocks.keys() for group in dates.values()),
            "Incomplete daily coverage")
    hours=defaultdict(set)
    for symbol,t,end,day,label,o,h,l,c,v,source in db.execute("""SELECT symbol,start_epoch,end_epoch,
            trade_date,start_et,open,high,low,close,volume,source FROM stock_hourly"""):
        require(symbol in stocks and source=="Yahoo Finance","Unknown hourly source or symbol")
        check_bar(o,h,l,c,v)
        require(type(t) is int and type(end) is int and 0<t<end<=now.timestamp() and end-t<=3600,
                "Invalid or incomplete hourly bar")
        local=datetime.fromtimestamp(t,now.tzinfo)
        require(local.date().isoformat()==day and local.strftime("%Y-%m-%d %H:%M")==label
                and local.weekday()<5 and 9<=local.hour<=15 and local.minute==30 and local.second==0,
                "Hourly session mismatch")
        hours[t].add(symbol)
    require(all(group==stocks.keys() for group in hours.values()),"Incomplete hourly coverage")
    import global_markets as world
    for table,universe in (("market_index_bars",world.MARKETS),("world_stock_bars",world.EQUITIES)):
        zones={s:z for _,_,s,z in universe}
        units="currency" if table=="world_stock_bars" else "NULL"
        for symbol,interval,t,day,zone,c,o,h,l,v,source,currency in db.execute(
                f"SELECT symbol,interval,epoch,session,timezone,close,open,high,low,volume,source,{units} FROM {table}"):
            require(symbol in zones and zone==zones[symbol] and source==world.SOURCE,"Market identity mismatch")
            if table=="world_stock_bars":
                require(currency==world.STOCKS[symbol]["currency"],"Wrong currency for "+symbol)
            require(interval in ("1h","1d") and type(t) is int and 0<t<=now.timestamp()+5,"Invalid market time")
            local=datetime.fromtimestamp(t,ZoneInfo(zone))
            require(local.date().isoformat()==day and (interval!="1d" or local.time()==datetime.min.time()),
                    "Market session mismatch")
            check_bar(o,h,l,c,v)
    for symbol,day,source,t,p,c in db.execute("""SELECT symbol,trade_date,source,observed_epoch,price,
                                              previous_close FROM stock_live_daily"""):
        require(source=="Four verified feeds" and re.fullmatch("[A-Z]{1,5}",symbol)
                and not re.fullmatch("SIM[A-Z]{2}",symbol)
                and all(number(v,True) for v in (t,p,c)) and t<=now.timestamp()+5
                and datetime.fromtimestamp(t,now.tzinfo).date().isoformat()==day,
                "Unsafe live observation")
    return stocks


def check_ranks(lines,expected):
    """Compare the Haskell output to independently calculated prices, returns and ranks."""
    require(bool(expected) and len(lines)==len(expected),"Missing or unexpected ranking rows")
    prior=None
    seen=set()
    for line in lines:
        parts=line.split("\t")
        require(len(parts)==6,"Malformed ranking row")
        stamp,symbol,name,price,change,rank=parts
        key=(stamp,symbol)
        require(key in expected and key not in seen,"Unknown or repeated ranking")
        seen.add(key)
        original,close,base=expected[key]
        plain(name)
        require(name==original and number(base,True),"Ranking identity mismatch")
        price,change,rank=float(price),float(change),int(rank)
        require(number(price,True) and number(change) and math.isclose(price,close,rel_tol=1e-12)
                and math.isclose(change,100*(close-base)/base,abs_tol=1e-9,rel_tol=1e-10),
                "Ranking price or return mismatch for "+symbol)
        if prior is None or prior[0]!=stamp:
            require(prior is None or stamp>prior[0],"Ranking dates out of order")
            position=1
            wanted=1
        else:
            position+=1
            require(change<prior[1] or (change==prior[1] and symbol>prior[2]),"Ranking out of order")
            wanted=prior[3] if change==prior[1] else position
        require(rank==wanted,"Incorrect rank for "+symbol)
        prior=(stamp,change,symbol,rank)


def check_model(row,prices,paths):
    require(len(prices)>=4 and all(number(p,True) for p in prices),"Invalid model input")
    require(len(paths)==10000 and all(number(p,True) for p in paths),"Invalid simulation path")
    require(row["tests"]==len(prices)-4 and number(row["next_bar"],True)
            and math.isclose(row["next_bar"],prices[-1]+(prices[-1]-prices[-4])/3,rel_tol=1e-10),
            "Forecast did not reconcile")
    for key in ("model_mae","unchanged_mae"):
        value=row[key]
        require((row["tests"]==0 and value is None) or
                (row["tests"]>0 and number(value) and value>=0),"Invalid backtest error")
    require(all(number(row[k],True) for k in ("p05","p50","p95")) and
            row["p05"]<=row["p50"]<=row["p95"],"Invalid forecast percentiles")
    ordered=sorted(paths)
    require([row["p05"],row["p50"],row["p95"]]==[ordered[i] for i in (499,4999,9499)],
            "Forecast percentiles did not reconcile")
    if row["tests"]:
        actual=prices[4:]
        for key,estimates in (
                ("model_mae",[prices[i]+(prices[i]-prices[i-3])/3 for i in range(3,len(prices)-1)]),
                ("unchanged_mae",prices[3:-1])):
            error=math.fsum(abs(a-b) for a,b in zip(actual,estimates))/len(actual)
            require(math.isclose(row[key],error,abs_tol=1e-10,rel_tol=1e-10),
                    "Backtest error did not reconcile")
