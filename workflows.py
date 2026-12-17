"""Add a Node(function, dependencies) and a WORKFLOWS entry to expose a new button."""
from dataclasses import dataclass, field
from datetime import date, timedelta
import json
from pathlib import Path
import subprocess
from time import perf_counter
from typing import Callable

import futures as f
import stock_bell as bell

ROOT = Path(__file__).resolve().parent


@dataclass(frozen=True)
class Settings:
    as_of: str = field(default_factory=lambda: (date.today() - timedelta(days=1)).isoformat())
    contract: str = "NQZ26"
    draws: int = 10000
    days: int = 1
    seed: int = 42
    database: Path = f.DATABASE
    output_dir: Path = ROOT


@dataclass(frozen=True)
class Node:
    function: Callable
    inputs: tuple = ()


def execution_order(target, nodes):
    """Check dependencies before running any node with side effects."""
    order, done, visiting = [], set(), set()

    def visit(name):
        if name in visiting:
            raise ValueError(f"Cycle at node {name}")
        if name not in nodes:
            raise ValueError(f"Unknown node {name}")
        if name in done:
            return
        visiting.add(name)
        for parent in nodes[name].inputs:
            visit(parent)
        visiting.remove(name)
        done.add(name)
        order.append(name)

    visit(target)
    return order


def run_workflow(target, settings=None, nodes=None):
    nodes = NODES if nodes is None else nodes
    settings = Settings() if settings is None else settings
    values, seconds = {}, {}
    for name in execution_order(target, nodes):
        node = nodes[name]
        start = perf_counter()
        values[name] = node.function(settings, *(values[p] for p in node.inputs))
        seconds[name] = perf_counter() - start
    return values[target], seconds


def prices(s):
    rows = f.query("SELECT close FROM nq_daily WHERE contract=? AND trade_date<=? ORDER BY trade_date",
                   (s.contract, s.as_of), s.database)
    return [row["close"] for row in rows]


def forecast_snapshot(s, data):
    # Distinguish historical cutoffs so they never become the newest live run.
    source = f"{s.contract} through {s.as_of}"
    return {"source": source, "run_id": f.save_run(source, data, s.database), **data["summary"]}


def bell_chart(s, result):
    path = s.output_dir / "stock_bell.svg"
    bell.draw(result, path)
    return str(path)


def scanner(s, runtime):
    command = (["lean", "--run", "StockScan.lean"] if runtime == "Lean"
               else ["runghc", "StockScan.hs"])
    result = subprocess.run(command + [str(Path(s.database).resolve()), s.as_of, str(s.draws), str(s.seed)],
                            cwd=ROOT, capture_output=True, text=True)
    if result.returncode:
        raise RuntimeError(result.stderr.strip())
    return json.loads(result.stdout)


NODES = {
    "prices": Node(prices),
    "forecast": Node(lambda s, p: f.forecast(p), ("prices",)),
    "save_forecast": Node(forecast_snapshot, ("forecast",)),
    "forecast_chart": Node(lambda s, data: str(f.plot_forecast(data, s.output_dir / "futures_chart.svg", s.contract)), ("forecast",)),
    "mc": Node(lambda s, run: f.scipy_monte_carlo(run["source"], s.draws, s.days, s.seed, s.database), ("save_forecast",)),
    "trend": Node(lambda s, p: float(f.linear_trend(p).slope), ("prices",)),
    "scan": Node(lambda s: bell.scan_returns(s.as_of, s.database)),
    "bell": Node(lambda s, rows: bell.fit_returns(rows, s.draws, s.seed), ("scan",)),
    "bell_chart": Node(bell_chart, ("bell",)),
    "save_bell": Node(lambda s, result: bell.save_simulation(result, s.seed, s.database), ("bell",)),
    "bell_report": Node(lambda s, path, run: {"chart": path, "run_id": run}, ("bell_chart", "save_bell")),
    "history": Node(lambda s: f.recent_runs(database=s.database)),
    "haskell": Node(lambda s: scanner(s, "Haskell")),
    "lean": Node(lambda s: scanner(s, "Lean")),
}

WORKFLOWS = {
    "Stock rankings": "scan", "Stock bell curve": "bell_report",
    "Save futures forecast": "save_forecast", "Futures chart": "forecast_chart",
    "Futures Monte Carlo": "mc", "Price trend": "trend", "Forecast history": "history",
    "Haskell scanner": "haskell", "Lean scanner": "lean",
}
