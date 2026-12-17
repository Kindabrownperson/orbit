"""Python entry points for the Haskell model, SQLite history and SciPy analysis."""
import json
from pathlib import Path
import subprocess
from xml.etree.ElementTree import Element, SubElement, ElementTree

from history import DATABASE, save_run, query, load_run, recent_runs


def forecast(prices=None):
    """Forecast from an iterable of settlements, a file path, or the built-in demo."""
    command = ["runghc", str(Path(__file__).with_name("Futures.hs")), "--chart"]
    if prices is None:
        command.append("--demo")
        settlements = ""
    elif isinstance(prices, (str, Path)):
        settlements = Path(prices).read_text()
    else:
        settlements = "\n".join(str(float(price)) for price in prices)
    result = subprocess.run(command, input=settlements, capture_output=True, text=True)
    if result.returncode:
        raise ValueError(result.stderr.strip())
    return json.loads(result.stdout)


def linear_trend(prices):
    """Return SciPy's LinregressResult for historical prices against session number."""
    from scipy.stats import linregress
    values = list(prices)
    if len(values) < 2:
        raise ValueError("At least two prices are required for a trend")
    return linregress(range(1, len(values) + 1), values)


def plot_forecast(data, output="futures_chart.svg", title="Forecast"):
    """Write the live or restored forecast to SVG and return its absolute path."""
    prices, predictions = data["prices"], data["predictions"]
    n = len(prices)
    lo, hi = min(prices + predictions), max(prices + predictions)
    padding = (hi - lo) * 0.12 or 1
    lo, hi = lo - padding, hi + padding

    def x(session):
        return 85 + (session - 1) * 640 / n

    def y(price):
        return 315 - (price - lo) * 210 / (hi - lo)

    svg = Element("svg", xmlns="http://www.w3.org/2000/svg", viewBox="0 0 800 420",
                  width="800", height="420", **{"font-family": "sans-serif"})

    def add(tag, **attrs):
        return SubElement(svg, tag, {k: str(v) for k, v in attrs.items()})

    def label(left, top, value, size=14):
        add("text", x=left, y=top, fill="#19384a", **{"font-size": size}).text = value

    def series(start, values, colour, dashed=False):
        points = " ".join(f"{x(i)},{y(v)}" for i, v in enumerate(values, start))
        add("polyline", points=points, fill="none", stroke=colour,
            **{"stroke-width": 3, "stroke-dasharray": "7 4" if dashed else "none"})

    add("rect", width=800, height=420, fill="#fafafa")
    label(28, 38, "Futures settlements   /   " + title, 24)
    label(28, 70, "Solid teal: actual     •     Dashed orange: one-session-ahead forecast")
    for tick in range(5):
        value = lo + (hi - lo) * tick / 4
        add("line", x1=85, x2=725, y1=y(value), y2=y(value), stroke="#d7dee2")
        label(12, y(value) + 4, f"{value:.5g}")
    series(1, prices, "#087e78")
    series(5, predictions, "#c55817", True)
    add("circle", cx=x(n + 1), cy=y(predictions[-1]), r=5, fill="#c55817")
    label(75, 342, "Session 1")
    label(590, 342, f"Next ({n + 1}): {predictions[-1]:.2f}")
    summary = data["summary"]
    if summary["test_sessions"]:
        label(28, 377, f"Mean absolute error    Model {summary['model_mae']:.2f}    |    Previous settlement {summary['baseline_mae']:.2f}")
    try:
        trend = linear_trend(prices)
    except ImportError:
        pass
    else:
        slope = trend.slope
        label(28, 401, f"Historical linear trend (SciPy): {slope:+.3g} points per session")
    ElementTree(svg).write(output, encoding="utf-8", xml_declaration=True)
    return Path(output).resolve()


def monte_carlo_from_db(source, paths=1000, days=5, seed=42, database=DATABASE):
    """Bootstrap terminal settlements from the newest saved run for this source."""
    command = ["runghc", str(Path(__file__).with_name("Futures.hs")), "--mc-db",
               str(database), str(source), str(paths), str(days), str(seed)]
    result = subprocess.run(command, capture_output=True, text=True)
    if result.returncode:
        raise ValueError(result.stderr.strip())
    return json.loads(result.stdout)


def scipy_monte_carlo(source="NQZ26 daily close", paths=10000, days=1, seed=42,
                      database=DATABASE):
    """Summarise the Haskell simulation of the latest saved SQL run with SciPy."""
    from scipy.stats import scoreatpercentile

    simulation = monte_carlo_from_db(source, paths, days, seed, database)
    endpoints = simulation["endpoints"]
    low, median, high = scoreatpercentile(endpoints, [5, 50, 95])
    return {
        "source": source, "run_id": simulation["run_id"], "paths": len(endpoints),
        "days": days, "seed": seed, "p05": float(low), "median": float(median),
        "p95": float(high),
    }
