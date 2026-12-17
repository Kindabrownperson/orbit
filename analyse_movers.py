"""Run the existing Haskell ranker and three-move model on a read-only market snapshot."""
import os
from datetime import datetime
from zoneinfo import ZoneInfo
from output_guard import check_snapshot, check_ranks, check_series, check_model, plain, require
import csv
import json
from pathlib import Path
import sqlite3
from statistics import mean
import subprocess
import tempfile
from contextlib import closing

import global_markets
import stock_bell
from history import DATABASE, save_run

ROOT = Path(__file__).resolve().parent
RANK = ROOT / "Market Orbit.app/Contents/MacOS/Orbit"


def execute(command, text=None):
    return subprocess.run(command, input=text, text=True, capture_output=True, check=True).stdout


OUTPUTS=("daily_ranks.csv","hourly_ranks.csv","daily_returns.svg","model_results.csv")


def analyse(folder, database=DATABASE):
    # Stage the entire run beside its destination. A rejected run changes no exports.
    with tempfile.TemporaryDirectory(dir=folder.parent) as tmp:
        staged=Path(tmp)
        generate(staged,database)
        require(all((staged/f).is_file() and (staged/f).stat().st_size for f in OUTPUTS),
                "Incomplete report set")
        folder.mkdir(exist_ok=True)
        require(all(not (folder/f).exists() or (folder/f).is_file() for f in OUTPUTS),
                "Invalid export destination")
        for f in OUTPUTS:
            os.replace(staged/f,folder/f)


def generate(folder,database):
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        snapshot = work / "snapshot.db"
        with closing(sqlite3.connect(database.resolve().as_uri()+"?mode=ro", uri=True)) as original, closing(sqlite3.connect(snapshot)) as copy:
            original.backup(copy)
            names=check_snapshot(copy)
            expected={"daily":{},"hourly":{}}
            for symbol in names:
                previous=None
                for stamp,close in copy.execute("SELECT trade_date,close FROM stock_daily WHERE symbol=? ORDER BY trade_date",(symbol,)):
                    if previous is not None:
                        expected["daily"][stamp,symbol]=(names[symbol],close,previous)
                    previous=close
            for sym,stamp,price,opening in copy.execute("""SELECT symbol,start_et,close,open FROM stock_hourly
                    WHERE trade_date IN (SELECT DISTINCT trade_date FROM stock_hourly ORDER BY 1 DESC LIMIT 5)"""):
                expected["hourly"][stamp,sym]=(names[sym],price,opening)
            world=global_markets.snapshot(copy,universe=global_markets.MARKETS+global_markets.EQUITIES)["markets"]
            last=copy.execute("SELECT max(trade_date) FROM stock_daily").fetchone()[0]
            stocks=[(s,c) for s,c in copy.execute("SELECT DISTINCT d.symbol, c.company_name FROM stock_daily d JOIN stock_companies c USING(symbol) ORDER BY 1")]
            daily={s:list(copy.execute("SELECT trade_date,close FROM stock_daily WHERE symbol=? ORDER BY trade_date",(s,))) for s,_ in stocks}
            hourly={s:list(copy.execute("SELECT start_et,close FROM stock_hourly_week WHERE symbol=? ORDER BY start_epoch",(s,))) for s,_ in stocks}
            indices={}
            for m in world:
                table="world_stock_bars" if m["sector"] else "market_index_bars"
                indices[m["symbol"]]=list(copy.execute(f"SELECT session,close FROM {table} WHERE symbol=? AND interval='1d' ORDER BY epoch",(m["symbol"],)))
        for interval,args in [('daily',[]),('hourly',['--hourly'])]:
            ranked=execute([RANK,snapshot]+args).splitlines()
            check_ranks(ranked,expected[interval])
            with (folder / (interval+"_ranks.csv")).open("w",newline="") as out:
                writer=csv.writer(out)
                writer.writerow(["session_ET","symbol","company","close_USD","change_pct","rank"])
                writer.writerows(line.split("\t") for line in ranked)
            print(interval,len(ranked),'rows',ranked[-len(names)],ranked[-1])
        bell=stock_bell.stock_bell(last,database=snapshot)
        stock_bell.draw(bell,folder/"daily_returns.svg")
        print("Daily cross-section",bell[3],bell[5])
        model=work/"Futures"
        execute(["ghc","-O","-outputdir",work,ROOT/"Futures.hs","-o",model])
        results=[]
        def run(name,symbol,kind,interval,series,zone="America/New_York"):
            for text in (name,symbol,kind):
                plain(text)
            check_series(series,datetime.now(ZoneInfo(zone)).replace(tzinfo=None))
            row=dict(instrument=name,symbol=symbol,kind=kind,interval=interval,observations=len(series))
            results.append(row)
            if not series:
                row['status']="No data"
                return
            if len({stamp[:10] for stamp,_ in series})<5:
                row["status"]="Withheld - fewer than five sessions"
                return
            row.update(last_bar_local=series[-1][0],last_price=series[-1][1])
            if len(series)<4:
                row['status']="Insufficient history"
                return
            data=json.loads(execute([model,"--chart"],"\n".join(str(p) for _,p in series)))
            stats=data['summary']
            row.update(status="Experimental forecast",next_bar=stats['next_settlement'],tests=stats['test_sessions'],
                       model_mae=stats['model_mae'],unchanged_mae=stats['baseline_mae'])
            # The original Monte Carlo runner reads saved runs. Keep them in a disposable DB.
            label=symbol+" "+interval
            db=work/"simulated.db"
            save_run(label,data,db)
            paths=sorted(json.loads(execute([model,"--mc-db",db,label,"10000","1","42"]))["endpoints"])
            row.update(p05=paths[499],p50=paths[4999],p95=paths[9499])
            check_model(row,[p for _,p in series],paths)
        for s,name in stocks:
            run(name,s,"US stock (USD)","daily",daily[s])
            run(name,s,"US stock (USD)","hourly",hourly[s])
        for m in world:
            symbol=m['symbol']
            kind="World stock ("+m["unit"]+")" if m["sector"] else "index (points)"
            run(m["name"],symbol,kind,"daily",indices[symbol],m["zone"])
            zone=global_markets.ZoneInfo(m["zone"])
            series=[(global_markets.dt.datetime.fromtimestamp(pt["t"],zone).strftime("%Y-%m-%d %H:%M"),pt["p"]) for pt in m["hours"]]
            run(m["name"],symbol,kind,"hourly",series,m["zone"])
        with (folder/"model_results.csv").open("w",newline="") as out:
            writer=csv.DictWriter(out,fieldnames=list(dict.fromkeys(k for row in results for k in row)))
            writer.writeheader()
            writer.writerows(results)
        for kind in ("US stock (USD)","index (points)"):
            for interval in ("daily","hourly"):
                group=[r for r in results if r["kind"]==kind and r["interval"]==interval and r.get("tests")]
                print(kind,interval,'lower MAE',sum(r["model_mae"]<r["unchanged_mae"] for r in group),'of',len(group),
                      'tests',sum(r['tests'] for r in group),'mean errors',mean(r['model_mae'] for r in group),mean(r['unchanged_mae'] for r in group))
        print("Skipped",[(r['symbol'],r['interval']) for r in results if r['status']!='Experimental forecast'])


if __name__=="__main__":
    analyse(ROOT/"Mover_Results")
