# Market Orbit for Apple silicon

## Build from source

On Apple silicon with macOS 14+, install Xcode Command Line Tools and GHC. From the project directory, initialise a new database and launch the app.

```sh
sqlite3 futures.sqlite3 < schema.sql
bash Open_Orbit.command
```

The repository excludes captured prices and local credentials. Try Live → Run demo for synthetic data.


Keep the app, Python scripts, SQL schema and futures.sqlite3 together. Open Market Orbit.app on macOS 14 or later. The sync scripts use /usr/bin/python3 with zoneinfo. The command-line developer tools supply Python on this Mac. Open_Orbit.command rebuilds the app using GHC and Swift.

- World shows 16 benchmarks and 40 stocks. Use Stocks to filter the list. Search by ticker, company, city, sector or exchange. Multiple terms narrow the results, for example Tokyo technology. Select Hourly or Daily and hover for the index level or share price in its original units. GBp denotes pence. Dates use exchange time. Daily changes use successive daily observations. A dash means no previous daily value is available. Yahoo may delay, revise or omit readings. The current session can still change.
- Week · 1h ranks the 30 US stocks by open-to-close return for each completed regular-session bar. The time marks the start in New York. The closing bar can be shorter than one hour. Correlation uses the last 20 bars.
- History adds complete daily closes after 18:00 New York time. Missing days are fetched on startup. The app retries every 30 minutes while open. The hourly and global views show up to five recent trading sessions.
- Live requires four matching credentialled feeds. It keeps verified observations separate from daily closes. Yahoo history needs no API keys. If verification fails and two or more available providers agree on price and prior close for the same session, the app can display a separate unverified view with timestamps. These prices never enter verified storage. Real-time verification supports US symbols only.
- Live → Run demo generates 30 synthetic tickers and updates the graph about every three seconds. Stop demo clears them. The examples never use your credentials or write quotes to disk. The trend for the selected symbol starts at two readings. For verified live tracking, the 30s or 60s settings allow a new sweep before the 90s expiry. Longer intervals can leave gaps.

For optional updates with the app closed, run Schedule_Markets.command once from your permanent project folder. It registers a per-user LaunchAgent for 23:35 Mac local time and at login. Check market_sync.log for the outcome. The Mac must have network access and access to this folder. To stop it, run the following in Terminal and remove the listed plist from your LaunchAgents folder.

    launchctl bootout gui/$(id -u)/local.market.orbit.daily

The agent file is ~/Library/LaunchAgents/local.market.orbit.daily.plist. Keep the original database safe when extracting another copy.

## When a feed or graph fails

Live skips malformed and demo tickers in a mixed watchlist. A failed request, redirect, HTTP error or invalid reply cannot add a verified point or extend the original 90-second expiry. The verification log shows brief reasons without response bodies. If a provider refuses access with HTTP 401 or 403, stop tracking, check that feed’s credentials and restart tracking. A 429 or 503 temporarily pauses that provider.

The last good historical graph stays in place when its refresh fails. If there is no saved history, use Retry. US rankings need a complete set of stocks for each bar. World can still update other symbols independently. Matching partial live reports are labelled unverified and kept out of the database.

Run `python3 analyse_movers.py` from this folder to regenerate the four local reports in Mover_Results. This requires GHC. The program checks a database snapshot, reconciles ranks, backtest errors and simulated percentiles, and stages the reports before replacing existing files. Failed validation leaves the previous set in place. Forecasts require at least five sessions. They are experimental and can perform worse than using the most recent price.

Run `./Open_Orbit.command --check` to check the Mac app with local data and simulated responses. Run `python3 -m unittest discover -v` for the Python and Haskell tests. The optional workflow tests require SciPy and Lean. The packaged database is a snapshot with US daily closes through 11 December 2026. Extract into a separate folder to preserve any newer local data. Open the updated Market Orbit.app to use the changes. Any keys entered in a previous session must be re-entered after quitting.
