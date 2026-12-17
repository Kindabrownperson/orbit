"""Corrupt copies and simulated HTTP failures only. No real requests or database writes."""
import datetime as dt
import sqlite3
import tempfile
import unittest
import urllib.error
from contextlib import closing
from pathlib import Path
from unittest.mock import patch

import analyse_movers as analysis
import global_markets as world
from daily_update import request_chart
from history import DATABASE, SCHEMA
from output_guard import OutputBlocked,check_model,check_ranks,check_series,check_snapshot
from test_market_bars import sample


class OutputTests(unittest.TestCase):
    def test_bad_requests_never_leave(self):
        with patch("urllib.request.build_opener") as network:
            for s in ["SIMAA","MU?foo","MU/","", "MU\n"]:
                with self.assertRaises(ValueError):
                    request_chart(s,"interval=1h")
            with self.assertRaises(ValueError):
                world.download("XOM","1h&extra")
            with self.assertRaises(ValueError):
                world.download("INJECT/","1h")
            for query in ["interval=1h&foo=1","interval=1d&period1=4&period2=2&includePrePost=false"]:
                with self.assertRaises(ValueError):
                    request_chart("MU",query)
            network.assert_not_called()

    def test_error_body_and_bad_status(self):
        with patch("urllib.request.build_opener") as network:
            reply=network.return_value.open.return_value.__enter__.return_value
            query="range=5d&interval=1h&includePrePost=false"
            reply.geturl.return_value="https://query1.finance.yahoo.com/v8/finance/chart/MU?"+query
            reply.status=200
            reply.read.return_value=b'{"chart":{"error":null,"result":[{}]}}'
            self.assertEqual(request_chart("MU",query)["chart"]["result"],[{}])
            for status,body in ((200,b'{"chart":{"error":"bad","result":[1]}}'),
                                (200,b'{"code":403,"chart":{"result":[{}]}}'),
                                (200,b"<html>invalid</html>"),(500,b'{"chart":{"result":[{}]}}')):
                reply.status=status
                reply.read.return_value=body
                with self.assertRaises(ValueError):
                    request_chart("MU",query)

    def test_failed_symbol_does_not_block_next(self):
        def response(s,i):
            if s=="^NYA":
                raise urllib.error.HTTPError("test",404,"missing",None,None)
            return sample(s,[1797021000],i)
        with closing(sqlite3.connect(":memory:")) as db:
            db.executescript(SCHEMA)
            errors,_=world.refresh(db,response,world.MARKETS[:2])
            self.assertIn("^NYA",errors)
            self.assertEqual(db.execute("SELECT DISTINCT symbol FROM market_index_bars").fetchall(),[("^GSPC",)])

    def test_bad_bar(self):
        data=sample("^NYA",[1797021000])
        data["chart"]["result"][0]["indicators"]["quote"][0]["low"]=[104]
        with self.assertRaises(OutputBlocked):
            world.parse(data,"^NYA","1h","America/New_York",1797023000)

    def test_bad_results(self):
        expected={("2026-12-11","MU"):("Micron",101,100)}
        valid="2026-12-11\tMU\tMicron\t101\t1\t1"
        check_ranks([valid],expected)
        for bad in [[],[valid,valid],[valid+"0"],[valid.replace("101","NaN")],[valid.replace("Micron","=1+1")]]:
            with self.assertRaises(OutputBlocked):
                check_ranks(bad,expected)
        now=dt.datetime(2026,12,13)
        for rows in [[("2026-12-14",101)],[("2026-12-11",float("inf"))],[("2026-12-11",1)]*2]:
            with self.assertRaises(OutputBlocked):
                check_series(rows,now)
        model=dict(tests=1,next_bar=6,model_mae=0,unchanged_mae=1,p05=5,p50=5,p95=5)
        check_model(model,[1,2,3,4,5],[5]*10000)
        for key,value in [("p05",7),("p05",4),("model_mae",3),("model_mae",-1),("next_bar",99),("p50",float('nan'))]:
            with self.assertRaises(OutputBlocked):
                check_model({**model,key:value},[1,2,3,4,5],[5]*10000)

    def test_preserves_previous_exports(self):
        with tempfile.TemporaryDirectory() as d:
            folder=Path(d)/"reports"
            folder.mkdir()
            for name in analysis.OUTPUTS:
                (folder/name).write_text("last valid")
            def broken(stage,db):
                (stage/analysis.OUTPUTS[0]).write_text("new data")
                raise OutputBlocked("late rejection")
            with patch.object(analysis,"generate",broken),self.assertRaises(OutputBlocked):
                analysis.analyse(folder)
            for name in analysis.OUTPUTS:
                self.assertEqual((folder/name).read_text(),"last valid")

    def test_bad_snapshots(self):
        with closing(sqlite3.connect(DATABASE.as_uri()+"?mode=ro",uri=True)) as src,closing(sqlite3.connect(":memory:")) as db:
            src.backup(db)
            check_snapshot(db)
            for sql in ["UPDATE stock_daily SET close=-1 WHERE symbol='MU'",
                        "DELETE FROM stock_daily WHERE symbol='MU' AND trade_date=(SELECT max(trade_date) FROM stock_daily)",
                        "UPDATE world_stock_bars SET currency='USD' WHERE symbol='HSBA.L'",
                        "UPDATE stock_companies SET company_name='=bad' WHERE symbol='GOOGL'",
                        "INSERT INTO stock_live_daily VALUES ('SIMAA','2026-12-11','Four verified feeds',1797022800,101,100)"]:
                db.execute(sql)
                self.assertGreater(db.execute("SELECT changes()").fetchone()[0],0)
                with self.assertRaises(OutputBlocked):
                    check_snapshot(db)
                db.rollback()
