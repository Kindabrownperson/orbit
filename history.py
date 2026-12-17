"""Persist immutable forecast snapshots in a local SQLite database."""
import hashlib
import json
import sqlite3
from contextlib import closing
from pathlib import Path

DATABASE = Path(__file__).with_name("futures.sqlite3")

SCHEMA = Path(__file__).with_name("schema.sql").read_text()

def save_run(source, data, database=DATABASE):
    digest = hashlib.sha256(json.dumps(data, sort_keys=True).encode()).hexdigest()
    summary = data["summary"]
    prices = data["prices"]
    predictions = data["predictions"]
    with closing(sqlite3.connect(database, timeout=30)) as conn, conn:
        conn.execute("PRAGMA foreign_keys = ON")
        conn.executescript(SCHEMA)
        conn.execute("BEGIN IMMEDIATE")
        previous = conn.execute(
            "SELECT run_id FROM runs WHERE source=? AND result_hash=?",
            (source, digest),
        ).fetchone()
        if previous:
            return previous[0]
        run_id = conn.execute(
            """INSERT INTO runs(source, result_hash, next_settlement, test_sessions,
                                model_mae, baseline_mae) VALUES (?, ?, ?, ?, ?, ?)""",
            (source, digest, summary["next_settlement"], summary["test_sessions"],
             summary["model_mae"], summary["baseline_mae"]),
        ).lastrowid
        rows = ((run_id, i + 1, prices[i] if i < len(prices) else None,
                 predictions[i - 4] if i >= 4 else None)
                for i in range(len(prices) + 1))
        conn.executemany("INSERT INTO sessions VALUES (?, ?, ?, ?)", rows)
        return run_id


def query(sql, params=(), database=DATABASE):
    """Execute a read-only SQL statement, returning rows as dictionaries."""
    uri = Path(database).resolve().as_uri() + "?mode=ro"
    with closing(sqlite3.connect(uri, uri=True)) as conn:
        conn.row_factory = sqlite3.Row
        return [dict(row) for row in conn.execute(sql, params)]


def recent_runs(limit=10, database=DATABASE):
    return query("SELECT * FROM runs ORDER BY run_id DESC LIMIT ?", (limit,), database)


def load_run(run_id, database=DATABASE):
    """Restore an immutable run in the same format returned by forecast()."""
    summary = query(
        "SELECT next_settlement, test_sessions, model_mae, baseline_mae FROM runs WHERE run_id=?",
        (run_id,), database,
    )
    if not summary:
        raise KeyError(f"No forecast run {run_id}")
    rows = query("SELECT actual, predicted FROM sessions WHERE run_id=? ORDER BY session",
                 (run_id,), database)
    return {"summary": summary[0],
            "prices": [row["actual"] for row in rows if row["actual"] is not None],
            "predictions": [row["predicted"] for row in rows if row["predicted"] is not None]}
