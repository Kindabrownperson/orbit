"""Exercise the ten validators against an intentionally inconsistent index."""
from pathlib import Path
import shutil
import sqlite3
import subprocess
from tempfile import TemporaryDirectory
import unittest

from history import SCHEMA


@unittest.skipUnless(shutil.which("runghc") and shutil.which("sqlite3"), "requires Haskell and SQLite")
class QualityChecks(unittest.TestCase):
    def test_corrupt_quotes_are_reported(self):
        with TemporaryDirectory() as folder:
            database = Path(folder) / "quality.db"
            with sqlite3.connect(database) as conn:
                conn.executescript(SCHEMA)
                conn.executemany("INSERT INTO stock_daily VALUES (?,?,?)", [
                    ("AAPL", "2025-01-02", 100), ("AAPL", "2025-01-03", 110),
                    ("AAPL", "2025-01-06", 121), ("XYZ", "2025-01-02", 50),
                    ("XYZ", "2025-01-06", 55), ("XYZ", "bad-date", -1)])
                conn.executescript("""
                    CREATE TABLE altered AS SELECT * FROM stock_daily_index;
                    DROP VIEW stock_daily_index;
                    CREATE VIEW stock_daily_index AS SELECT * FROM altered;
                    DELETE FROM altered WHERE symbol='XYZ' AND trade_date='2025-01-02';
                    INSERT INTO altered SELECT * FROM altered WHERE symbol='AAPL' AND trade_date='2025-01-02';
                    UPDATE altered SET previous_date='wrong', previous_close=43, change_pct=50
                    WHERE symbol='AAPL' AND trade_date='2025-01-03';
                """)
            lines = subprocess.check_output(
                ["runghc", str(Path(__file__).with_name("StockQuality.hs")), str(database)],
                text=True).splitlines()
        issues = [line.split("\t") for line in lines]
        expected = {"validSessionDates", "positiveCloses", "knownCompanies", "uniqueTickerDays",
                    "indexedQuotes", "sessionCoverage", "priorSessionDates", "priorSessionCloses",
                    "dailyChanges", "compoundedChanges"}
        self.assertEqual({row[0] for row in issues if row[2] == "Review"}, expected)
        self.assertTrue(any(row[:5] == ["sessionCoverage","Trading session coverage","Review","XYZ","2025-01-03"]
                            for row in issues))
