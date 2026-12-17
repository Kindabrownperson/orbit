import datetime as dt
import sqlite3
import unittest
from zoneinfo import ZoneInfo
from daily_update import SCHEMA, NY
import hourly_update as us
import global_markets as world


def sample(symbol, stamps, interval="1h"):
    return {"chart":{"result":[{"meta":{"symbol":symbol,"dataGranularity":interval,
            "currency":"USD","exchangeTimezoneName":NY.key},"timestamp":stamps,
            "indicators":{"quote":[{k:[v]*len(stamps) for k,v in
            dict(open=100,close=102,high=103,low=99,volume=2).items()}]}}]}}


class Bars(unittest.TestCase):
    def test_incomplete_and_tick(self):
        start = dt.datetime(2026,12,11,9,30,tzinfo=NY)
        stamps = [int(start.timestamp()) + 3600*i for i in range(7)]
        stamps.append(stamps[0]+23400)
        data=sample("MU",stamps)
        self.assertEqual(len(us.hourly_rows(data,"MU",start+dt.timedelta(minutes=61))),1)
        rows=list(us.hourly_rows(data,"MU",start+dt.timedelta(hours=7)))
        self.assertEqual(len(rows),7)
        self.assertEqual(rows[-1][2]-rows[-1][1],1800)
        with self.assertRaises(ValueError):
            us.hourly_rows(data,"MSFT",start)

    def test_local_dates_and_latest_five(self):
        with sqlite3.connect(":memory:") as db:
            db.executescript(SCHEMA)
            t=int(dt.datetime(2026,12,1,9,tzinfo=ZoneInfo("Australia/Sydney")).timestamp())
            stamps=[t+86400*i for i in (0,1,2,3,6,7)]
            for _ in range(2):
                world.refresh(db,lambda s,i:sample(s,stamps,i))
            results=world.snapshot(db)["markets"]
            self.assertEqual(len(results),16)
            self.assertEqual(db.execute("SELECT COUNT(*) FROM market_index_bars").fetchone(),(16*6*2,))
            self.assertTrue(all(len(m["days"])==len(m["hours"])==5 for m in results))
            by_city={m["city"]:m for m in results}
            self.assertEqual(by_city["Sydney"]["hours"][-1]["date"],"2026-12-08")
            self.assertEqual(by_city["London"]["hours"][-1]["date"],"2026-12-07")

    def test_real_cache_read_only(self):
        if not world.DATABASE.exists():
            self.skipTest("No local database")
        with sqlite3.connect(world.DATABASE.as_uri()+"?mode=ro",uri=True) as db:
            self.assertEqual(db.execute("PRAGMA quick_check").fetchone(),("ok",))
            for m in world.snapshot(db)["markets"]:
                for key in ("hours","days"):
                    stamps=[p["t"] for p in m[key]]
                    self.assertEqual(stamps,sorted(set(stamps)))
                    self.assertLessEqual(len({p["date"] for p in m[key]}),5)
