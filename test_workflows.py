import importlib.util
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from dataclasses import replace
from pathlib import Path
from xml.etree import ElementTree

import futures as f
import stock_bell as bell
from history import SCHEMA
from workflows import NODES, WORKFLOWS, Node, Settings, execution_order, run_workflow, scanner

SCIPY = importlib.util.find_spec("scipy") is not None


class Workflows(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.db = self.root / "tiny.db"
        self.s = Settings("2026-01-04", "TEST", 12, 2, 7, self.db, self.root)
        with sqlite3.connect(self.db) as db:
            db.executescript(SCHEMA)
            db.executemany("INSERT INTO stock_daily VALUES (?,?,?)", [
                (ticker, day, price) for ticker, day1, day2 in [("AAA", 10, 11), ("BBB", 20, 18)]
                for day, price in [("2026-01-02", day1), ("2026-01-03", day2)]])
            db.executemany("INSERT INTO nq_daily VALUES ('TEST',?,?, 'fixture')",
                           [(f"2025-12-0{i}",i) for i in range(1,6)])

    def action(self, target):
        return run_workflow(target, self.s)[0]

    def test_registry_and_shared_dependency(self):
        for key in WORKFLOWS.values():
            self.assertEqual(execution_order(key, NODES)[-1], key)
        calls = []
        nodes = {"read": Node(lambda s: calls.append(1) or 3),
                 "both": Node(lambda s,a,b: a+b, ("read","read"))}
        result, times = run_workflow("both", self.s, nodes)
        self.assertEqual((result,calls), (6,[1]))
        self.assertEqual(list(times), ["read","both"])
        for parent in ("missing","both"):
            nodes["both"] = Node(lambda s: None, ("read",parent))
            with self.assertRaises(ValueError):
                run_workflow("both", self.s, nodes)
        self.assertEqual(calls,[1])

    def test_stock_analysis_and_persistence(self):
        rows = self.action("scan")
        self.assertEqual([r["symbol"] for r in rows], ["AAA","BBB"])
        self.assertAlmostEqual(rows[0]["pct"],10)
        result = bell.stock_bell(self.s.as_of,12,7,self.db)
        self.assertAlmostEqual(result[3].mean,0)
        self.assertAlmostEqual(result[3].stdev,10)
        report = self.action("bell_report")
        self.assertTrue(ElementTree.parse(report["chart"]).getroot().tag.endswith("svg"))
        saved = f.query("SELECT return_pct FROM stock_bell_draws WHERE run_id=? ORDER BY draw_number",
                        (report["run_id"],),self.db)
        self.assertEqual([r["return_pct"] for r in saved],list(result[4]))
        for rows,n in [([],10),([{"pct":0}]*2,10),([],0)]:
            with self.assertRaises(ValueError):
                bell.fit_returns(rows,n,7)

    def test_scanner_index_and_cutoff(self):
        sql = "WITH cutoff(as_of) AS (VALUES (?)) " + bell.SCAN_SQL
        plan = f.query("EXPLAIN QUERY PLAN "+sql,(self.s.as_of,),self.db)
        self.assertTrue(any("stock_daily_by_date" in r["detail"] for r in plan))
        self.assertEqual(bell.scan_returns("2025-01-01",self.db),[])
        self.assertEqual(run_workflow("prices",replace(self.s,as_of="2025-12-02"))[0],[1,2])

    @unittest.skipUnless(shutil.which("runghc"), "requires runghc")
    def test_futures_history_charts_and_simulation(self):
        run = self.action("save_forecast")
        self.assertEqual(run["next_settlement"],6)
        self.assertEqual(self.action("save_forecast")["run_id"],run["run_id"])
        self.assertEqual(self.action("history")[0]["run_id"],run["run_id"])
        self.assertEqual(f.load_run(run["run_id"],self.db)["prices"],[1,2,3,4,5])
        self.assertEqual(f.monte_carlo_from_db(run["source"],12,2,7,self.db)["endpoints"],[7]*12)
        self.assertTrue(ElementTree.parse(self.action("forecast_chart")).getroot().tag.endswith("svg"))
        with self.assertRaises(KeyError):
            f.load_run(-1,self.db)
        with self.assertRaises(ValueError):
            f.forecast([1,2])
        file = self.root / "prices.txt"
        file.write_text("1\n2\n3\n4\n")
        self.assertEqual(f.forecast(file)["summary"]["next_settlement"],5)

    @unittest.skipUnless(shutil.which("runghc"), "requires runghc")
    def test_scanner_empty(self):
        with self.assertRaisesRegex(RuntimeError,"No paired stock returns"):
            scanner(replace(self.s,as_of="2000-01-01"),"Haskell")

    @unittest.skipUnless(SCIPY and shutil.which("runghc"), "requires SciPy and runghc")
    def test_scipy_pipeline(self):
        self.assertAlmostEqual(self.action("trend"),1)
        self.assertEqual(self.action("mc")["median"],7)
        self.assertEqual(self.action("haskell")["draws"],12)

    @unittest.skipUnless(SCIPY and shutil.which("lean"), "requires Lean and SciPy")
    def test_lean_pipeline(self):
        self.assertEqual(self.action("lean")["stocks"],2)

    def test_cli_and_panel_import(self):
        import control_panel
        self.assertTrue(callable(control_panel.main))
        for script in ("simulate.py","stock_bell.py","chart.py"):
            result = subprocess.run([sys.executable,str(Path(__file__).with_name(script)),"--help"],
                                    capture_output=True,text=True)
            self.assertEqual(result.returncode,0,result.stderr)


if __name__ == "__main__":
    unittest.main()
