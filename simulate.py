"""Run the SQLite → Haskell → SciPy futures simulation."""
import argparse
import json
from pathlib import Path

from futures import DATABASE, scipy_monte_carlo


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", default="NQZ26 daily close")
    parser.add_argument("--database", type=Path, default=DATABASE)
    parser.add_argument("--paths", type=int, default=10000)
    parser.add_argument("--days", type=int, default=1)
    parser.add_argument("--seed", type=int, default=42)
    args = parser.parse_args()
    try:
        report = scipy_monte_carlo(**vars(args))
    except ModuleNotFoundError as error:
        if error.name != "scipy":
            raise
        parser.exit(1, "SciPy is required. Install it with python -m pip install scipy\n")
    except (ValueError, OSError) as error:
        parser.exit(1, f"{error}\n")
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
