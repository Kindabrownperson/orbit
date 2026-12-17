import datetime as dt
from pathlib import Path
import sqlite3
import tempfile
import unittest

from daily_update import NY, cutoff, update
from history import SCHEMA


class Daily(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.path = Path(folder.name) / "test.db"
        self.db = sqlite3.connect(self.path)
        self.addCleanup(self.db.close)
        self.db.executescript(SCHEMA)
        with self.db:
            self.db.executemany("INSERT INTO stock_daily VALUES (?,?,?)",
                                [(s,"2026-11-27",100) for s in ("MU","AAPL")])
        self.now = dt.datetime(2026,12,1,18,5,tzinfo=NY)

    def feed(self, symbol, start, end):
        stamps = [int(dt.datetime.fromisoformat(d+"T09:30").replace(tzinfo=NY).timestamp())
                  for d in ("2026-11-27","2026-11-30","2026-12-01")]
        return {"chart":{"result":[{"meta":{"symbol":symbol, "currency":"USD",
            "exchangeTimezoneName":NY.key, "dataGranularity":"1d"}, "timestamp":stamps,
            "indicators":{"quote":[{"close":[99,101,103]}]}}]}}

    def test_sync(self):
        update(self.path,self.now,self.feed)
        update(self.path,self.now,self.feed)
        self.assertEqual(self.db.execute("SELECT COUNT(*) FROM stock_daily").fetchone(),(6,))
        self.assertEqual(self.db.execute("SELECT COUNT(*) FROM stock_daily_imports").fetchone(),(2,))
        self.assertEqual(self.db.execute("SELECT previous_close FROM stock_daily_index WHERE trade_date='2026-11-30'").fetchone(),(100,))
        self.assertEqual(self.db.execute("SELECT COUNT(*) FROM stock_live_daily").fetchone(),(0,))

    def test_clock(self):
        self.assertEqual(cutoff(self.now.replace(hour=17)).isoformat(),"2026-11-30")
        self.assertEqual(cutoff(self.now.replace(day=13)).isoformat(),"2026-12-11")
        update(self.path,self.now.replace(hour=17),self.feed)
        self.assertEqual(self.db.execute("SELECT MAX(trade_date) FROM stock_daily").fetchone(),("2026-11-30",))

    def test_incomplete(self):
        def incomplete(symbol,*args):
            data=self.feed(symbol,*args)
            if symbol=="MU":
                row=data["chart"]["result"][0]
                del row["timestamp"][1]
                del row["indicators"]["quote"][0]["close"][1]
            return data
        with self.assertRaisesRegex(ValueError,"Incomplete"):
            update(self.path,self.now,incomplete)
        self.assertEqual(self.db.execute("SELECT COUNT(*) FROM stock_daily").fetchone(),(2,))

    def test_corrupt(self):
        def corrupt(symbol,*args):
            data=self.feed(symbol,*args)
            data["chart"]["result"][0]["indicators"]["quote"][0]["close"][1]=None
            return data
        with self.assertRaises(ValueError):
            update(self.path,self.now,corrupt)
        self.assertEqual(self.db.execute("SELECT COUNT(*) FROM stock_daily").fetchone(),(2,))
