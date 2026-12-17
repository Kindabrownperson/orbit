"""Render Haskell forecasts. Usage: python3 chart.py [settlements.txt]"""
import argparse
from pathlib import Path

from futures import DATABASE, forecast, plot_forecast, save_run


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("prices", nargs="?", type=Path)
    parser.add_argument("--output", type=Path, default=Path("futures_chart.svg"))
    args = parser.parse_args()
    data = forecast(args.prices)
    source = str(args.prices.resolve()) if args.prices else "Synthetic demo"
    run_id = save_run(source, data)
    print(f"Saved forecast run {run_id} in {DATABASE}")
    title = args.prices.name if args.prices else source
    print(plot_forecast(data, args.output, title))


if __name__ == "__main__":
    main()
