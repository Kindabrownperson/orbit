"""Fit a cross-sectional normal model to SQL stock returns and chart its simulation."""
import argparse
import sqlite3
from contextlib import closing
from datetime import date, timedelta
from math import ceil, floor
from pathlib import Path
from random import Random
from statistics import NormalDist, mean, pstdev
from xml.etree.ElementTree import Element, SubElement, ElementTree

from history import DATABASE, SCHEMA, query


SCAN_SQL = Path(__file__).with_name("stock_scan.sql").read_text()


def scan_returns(as_of, database=DATABASE):
    return query("WITH cutoff(as_of) AS (VALUES (?)) " + SCAN_SQL, (as_of,), database)


def stock_bell(as_of, draws=10000, seed=42, database=DATABASE):
    """Use the last two stored market dates on or before as_of."""
    return fit_returns(scan_returns(as_of, database), draws, seed)


def fit_returns(rows, draws, seed):
    if draws < 1:
        raise ValueError("A positive simulation size is required")
    returns = [r["pct"] for r in rows]
    if len(returns) < 2 or pstdev(returns) == 0:
        raise ValueError("A fitted bell curve needs at least two distinct returns")
    model = NormalDist(mean(returns), pstdev(returns))
    try:
        from scipy.stats import norm
    except ImportError:
        engine = "Python random"
        rng = Random(seed)
        samples = [rng.gauss(model.mean, model.stdev) for _ in range(draws)]
    else:
        engine = "SciPy"
        samples = norm.rvs(loc=model.mean, scale=model.stdev, size=draws, random_state=seed)
    return rows[0]["previous_date"], rows[0]["trade_date"], rows, model, samples, engine


def save_simulation(result, seed, database=DATABASE):
    start, end, rows, model, samples, engine = result
    with closing(sqlite3.connect(database)) as db, db:
        db.execute("PRAGMA foreign_keys = ON")
        db.executescript(SCHEMA)
        run_id = db.execute(
            """INSERT INTO stock_bell_runs
               (previous_date, trade_date, stock_count, mean_pct, stddev_pct, seed, engine, draw_count)
               VALUES (?, ?, ?, ?, ?, ?, ?, ?)""",
            (start, end, len(rows), model.mean, model.stdev, seed, engine, len(samples)),
        ).lastrowid
        db.executemany("INSERT INTO stock_bell_draws VALUES (?, ?, ?)",
                       ((run_id, n, float(value)) for n, value in enumerate(samples, 1)))
        return run_id


def draw(result, output):
    start, end, rows, model, simulated, engine = result
    observed = [r["pct"] for r in rows]
    low = floor(min(min(observed), min(simulated)))
    high = ceil(max(max(observed), max(simulated)))
    width = (high-low)/20

    def density(values):
        bins = [0]*20
        for v in values:
            bins[min(19, int((v-low)/width))] += 1
        return [n/(len(values)*width) for n in bins]

    actual, trial = density(observed), density(simulated)
    peak = max(max(actual), max(trial), model.pdf(model.mean))*1.08
    svg = Element("svg", xmlns="http://www.w3.org/2000/svg", viewBox="0 0 850 430")
    def item(tag, **attrs):
        return SubElement(svg, tag, {k:str(v) for k,v in attrs.items()})
    def label(x,y,s,size=14):
        item("text", x=x,y=y,fill="#233443", **{"font-size":size,"font-family":"sans-serif"}).text=s
    def y(v):
        return 330-205*v/peak
    def x(v):
        return 65+720*(v-low)/(high-low)
    item("rect",width=850,height=430,fill="#fcfcfa")
    label(35,36,"Daily returns across the stock sample",26)
    label(35,65,f"{start} to {end}   |   {len(rows)} stocks   |   {len(simulated):,} normal draws")
    label(35,94,"Teal bars: observed    •    Blue steps: simulated    •    Orange curve: fitted normal")
    for i,v in enumerate(actual):
        item("rect",x=65+36*i,y=y(v),width=35,height=330-y(v),fill="#7ebfb6")
    for pts,colour in [([(65+36*(i+j),y(v)) for i,v in enumerate(trial) for j in (0,1)],"#324a78"),
                       ([(65+3*i,y(model.pdf(low+(high-low)*i/240))) for i in range(241)],"#b34c19")]:
        item("polyline",points=" ".join(f"{a},{b}" for a,b in pts),fill="none",
             stroke=colour,**{"stroke-width":2.5})
    for i in range(5):
        val=low+(high-low)*i/4
        label(x(val)-12,353,f"{val:g}%")
    label(35,385,f"Mean {model.mean:+.2f}%    |    Standard deviation {model.stdev:.2f} percentage points")
    label(35,411,"Horizontal axis: daily price return    •    Vertical axis: probability density")
    ElementTree(svg).write(output,encoding="utf-8",xml_declaration=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--as-of", type=date.fromisoformat, default=date.today()-timedelta(days=1))
    parser.add_argument("--output", type=Path, default=Path("stock_bell.svg"))
    parser.add_argument("--seed", type=int, default=42)
    args = parser.parse_args()
    result = stock_bell(args.as_of.isoformat(), seed=args.seed)
    print("SQLite simulation run:", save_simulation(result, args.seed))
    draw(result,args.output)
    print(result[:2],result[2][0],result[2][-1],result[3],result[-1],args.output)
