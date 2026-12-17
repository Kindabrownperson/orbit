"""Fit the Haskell scanner's SQLite snapshot using SciPy."""
import json
from math import isfinite
from statistics import NormalDist
import sys

from stock_bell import save_simulation


def fit_snapshot(rows, database, draws, seed):
    from scipy.stats import norm
    values = [row["pct"] for row in rows]
    if len(values) < 2 or not all(map(isfinite, values)):
        raise ValueError("Need at least two finite stock returns")
    mu, sigma = norm.fit(values)
    if not isfinite(sigma) or sigma <= 0:
        raise ValueError("A bell curve needs varying returns")
    samples = norm.rvs(loc=mu, scale=sigma, size=draws, random_state=seed)
    result = (rows[0]["previous_date"], rows[0]["trade_date"], rows,
              NormalDist(mu, sigma), samples, "SciPy")
    run_id = save_simulation(result, seed, database)
    return dict(run_id=run_id, trade_date=result[1], stocks=len(rows),
                draws=draws, mean_pct=float(mu), stddev_pct=float(sigma))


if __name__ == "__main__":
    database, draws, seed = sys.argv[1:]
    try:
        print(json.dumps(fit_snapshot(json.load(sys.stdin), database, int(draws), int(seed))))
    except ModuleNotFoundError as exc:
        if exc.name != "scipy":
            raise
        sys.exit("SciPy is required in the active python3 environment.")
