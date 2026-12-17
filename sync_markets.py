"""Daily catch-up entry point for a local macOS LaunchAgent."""
import datetime
import sys
import daily_update
import hourly_update
import global_markets


def sync():
    failed = False
    for name, task in [("daily",daily_update.update),("hourly",hourly_update.update),
                       ("world",lambda:global_markets.main(stocks=True))]:
        try:
            summary=task()
            if name=="world":
                gaps=[m["symbol"] for m in summary["markets"] if m["error"]]
                summary=summary["notice"] or ("Partial coverage "+", ".join(gaps) if gaps else "All indices saved")
            print(datetime.datetime.now().isoformat(), name, summary)
        except Exception as error:
            print(datetime.datetime.now().isoformat(), name, type(error).__name__, str(error),file=sys.stderr)
            failed = True
    return int(failed)


if __name__=="__main__":
    sys.exit(sync())
