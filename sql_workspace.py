"""Build the portable SQL workspace from a consistent SQLite backup."""
from output_guard import check_snapshot, require
import base64
from contextlib import closing
import json
from pathlib import Path
import sqlite3
import subprocess
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parent
VENDOR = ROOT / "vendor" / "sqljs"


def encoded(path):
    return base64.b64encode(path.read_bytes()).decode("ascii")


def build_workspace(database, charts, as_of):
    with TemporaryDirectory() as folder:
        backup = Path(folder) / "workspace.sqlite3"
        with closing(sqlite3.connect(database.resolve().as_uri() + "?mode=ro", uri=True)) as source:
            with closing(sqlite3.connect(backup)) as copy:
                source.backup(copy)
                check_snapshot(copy)
                copy.execute("""CREATE TABLE quality_checks (
                    function_name TEXT, check_name TEXT, status TEXT,
                    symbol TEXT, trade_date TEXT, finding TEXT)""")
                try:
                    audit = subprocess.run(["runghc", str(ROOT / "StockQuality.hs"), str(backup)],
                                           text=True, capture_output=True, check=True)
                    records = [line.split("\t") for line in audit.stdout.splitlines()]
                except (OSError, subprocess.CalledProcessError) as exc:
                    raise RuntimeError("Output blocked · Stock quality audit unavailable") from exc
                require(len(records)==10 and len({row[0] for row in records})==10 and
                        all(len(row)==6 and row[2]=="Pass" for row in records),
                        "Stock quality audit did not pass")
                copy.executemany("INSERT INTO quality_checks VALUES (?,?,?,?,?,?)", records)
                copy.commit()
        html = (ROOT / "sql_workspace.html").read_text()
        replacements = {
            "{{SQLJS_LICENSE}}": (VENDOR / "LICENSE").read_text(),
            "{{SQLJS}}": (VENDOR / "sql-wasm.js").read_text(),
            "{{WASM}}": encoded(VENDOR / "sql-wasm.wasm"), "{{DATABASE}}": encoded(backup),
            "{{CHARTS}}": "".join(charts), "{{AS_OF}}": json.dumps(as_of),
            "{{SCAN_SQL}}": json.dumps("WITH cutoff(as_of) AS (VALUES (:day))\n" +
                                       (ROOT / "stock_scan.sql").read_text().strip()),
        }
        for key, value in replacements.items():
            html = html.replace(key, value)
        return html
