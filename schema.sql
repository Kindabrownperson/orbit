CREATE TABLE IF NOT EXISTS runs (
    run_id INTEGER PRIMARY KEY,
    source TEXT NOT NULL,
    saved_utc TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    result_hash TEXT NOT NULL,
    next_settlement REAL NOT NULL,
    test_sessions INTEGER NOT NULL,
    model_mae REAL,
    baseline_mae REAL,
    UNIQUE(source, result_hash)
);
CREATE INDEX IF NOT EXISTS runs_source_recent ON runs(source, run_id DESC);
CREATE TABLE IF NOT EXISTS sessions (
    run_id INTEGER NOT NULL REFERENCES runs(run_id),
    session INTEGER NOT NULL,
    actual REAL,
    predicted REAL,
    PRIMARY KEY(run_id, session)
) WITHOUT ROWID;
CREATE VIEW IF NOT EXISTS forecast_results AS
    SELECT run_id, session, predicted, actual, abs(predicted - actual) AS absolute_error
    FROM sessions WHERE predicted IS NOT NULL;

CREATE TABLE IF NOT EXISTS nq_daily (
    contract TEXT NOT NULL,
    trade_date TEXT NOT NULL,
    close REAL NOT NULL,
    source_url TEXT NOT NULL,
    PRIMARY KEY (contract, trade_date)
) WITHOUT ROWID;

CREATE TABLE IF NOT EXISTS stock_daily (
    symbol TEXT NOT NULL, trade_date TEXT NOT NULL, close REAL NOT NULL,
    PRIMARY KEY(symbol, trade_date)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS stock_daily_by_date ON stock_daily(trade_date, symbol);

CREATE VIEW IF NOT EXISTS stock_performance AS
WITH dates AS (
    SELECT trade_date, lag(trade_date) OVER (ORDER BY trade_date) AS previous_date
    FROM (SELECT DISTINCT trade_date FROM stock_daily)
), returns AS (
    SELECT a.trade_date, d.previous_date, a.symbol, a.close,
           b.close AS previous_close, 100.0 * (a.close / b.close - 1) AS return_pct
    FROM dates d JOIN stock_daily a USING(trade_date)
    JOIN stock_daily b ON b.trade_date=d.previous_date AND b.symbol=a.symbol
    WHERE b.close > 0
)
SELECT *, rank() OVER (PARTITION BY trade_date ORDER BY return_pct DESC) AS performance_rank
FROM returns;

CREATE TABLE IF NOT EXISTS stock_bell_runs (
    run_id INTEGER PRIMARY KEY, previous_date TEXT NOT NULL, trade_date TEXT NOT NULL,
    stock_count INTEGER NOT NULL, mean_pct REAL NOT NULL, stddev_pct REAL NOT NULL,
    seed INTEGER NOT NULL, engine TEXT NOT NULL, draw_count INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS stock_bell_draws (
    run_id INTEGER NOT NULL REFERENCES stock_bell_runs ON DELETE CASCADE,
    draw_number INTEGER NOT NULL, return_pct REAL NOT NULL,
    PRIMARY KEY (run_id, draw_number)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS stock_bell_by_return ON stock_bell_draws(run_id, return_pct);

CREATE TABLE IF NOT EXISTS stock_companies (
    symbol TEXT PRIMARY KEY, company_name TEXT NOT NULL
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS stock_company_by_name ON stock_companies(company_name COLLATE NOCASE);
INSERT OR IGNORE INTO stock_companies(symbol, company_name) VALUES
    ('AAPL', 'Apple Inc.'),
    ('ADBE', 'Adobe Inc.'),
    ('ADP', 'Automatic Data Processing'),
    ('AMAT', 'Applied Materials'),
    ('AMD', 'Advanced Micro Devices'),
    ('AMGN', 'Amgen'),
    ('AMZN', 'Amazon'),
    ('AVGO', 'Broadcom'),
    ('BKNG', 'Booking Holdings'),
    ('COST', 'Costco'),
    ('CRWD', 'CrowdStrike'),
    ('CSCO', 'Cisco'),
    ('GILD', 'Gilead Sciences'),
    ('GOOGL', 'Alphabet Inc. (Class A)'),
    ('INTC', 'Intel'),
    ('INTU', 'Intuit'),
    ('ISRG', 'Intuitive Surgical'),
    ('KLAC', 'KLA Corporation'),
    ('LRCX', 'Lam Research'),
    ('META', 'Meta Platforms'),
    ('MSFT', 'Microsoft'),
    ('MU', 'Micron Technology'),
    ('NFLX', 'Netflix'),
    ('NVDA', 'Nvidia'),
    ('PANW', 'Palo Alto Networks'),
    ('PEP', 'PepsiCo'),
    ('QCOM', 'Qualcomm'),
    ('SBUX', 'Starbucks'),
    ('TSLA', 'Tesla, Inc.'),
    ('TXN', 'Texas Instruments');

CREATE VIEW IF NOT EXISTS stock_daily_index AS
WITH dates AS (
    SELECT trade_date, lag(trade_date) OVER (ORDER BY trade_date) AS previous_date
    FROM (SELECT DISTINCT trade_date FROM stock_daily)
)
SELECT a.trade_date, a.symbol, c.company_name, a.close, dates.previous_date,
       b.close AS previous_close, 100.0 * (a.close - b.close) / NULLIF(b.close,0) AS change_pct
FROM stock_daily a JOIN dates USING (trade_date)
LEFT JOIN stock_companies c USING (symbol)
LEFT JOIN stock_daily b ON b.symbol=a.symbol AND b.trade_date=dates.previous_date;

-- The most recent accepted observation for each US trading day is not a closing bar.
CREATE TABLE IF NOT EXISTS stock_live_daily (
    symbol TEXT NOT NULL,
    trade_date TEXT NOT NULL,
    source TEXT NOT NULL,
    observed_epoch REAL NOT NULL CHECK(observed_epoch > 0),
    price REAL NOT NULL CHECK(price > 0),
    previous_close REAL NOT NULL CHECK(previous_close > 0),
    PRIMARY KEY(symbol, trade_date, source)
) WITHOUT ROWID;

CREATE TABLE IF NOT EXISTS stock_daily_imports (
    trade_date TEXT PRIMARY KEY,
    source TEXT NOT NULL,
    symbol_count INTEGER NOT NULL,
    imported_utc TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
) WITHOUT ROWID;

CREATE TABLE IF NOT EXISTS stock_hourly (
    symbol TEXT NOT NULL,
    start_epoch INTEGER NOT NULL,
    end_epoch INTEGER NOT NULL CHECK(end_epoch > start_epoch),
    trade_date TEXT NOT NULL,
    start_et TEXT NOT NULL,
    open REAL NOT NULL CHECK(open > 0),
    high REAL NOT NULL,
    low REAL NOT NULL CHECK(low > 0),
    close REAL NOT NULL CHECK(close > 0),
    volume INTEGER CHECK(volume >= 0),
    source TEXT NOT NULL,
    CHECK(low <= min(open,close) AND high >= max(open,close)),
    PRIMARY KEY(symbol,start_epoch)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS stock_hourly_by_date ON stock_hourly(trade_date, start_epoch);

CREATE VIEW IF NOT EXISTS stock_hourly_week AS
SELECT h.*, coalesce(c.company_name,h.symbol) AS company_name,
       100.0*(h.close-h.open)/h.open AS change_pct
FROM stock_hourly h LEFT JOIN stock_companies c USING(symbol)
WHERE h.trade_date IN (SELECT DISTINCT trade_date FROM stock_hourly ORDER BY trade_date DESC LIMIT 5);

-- Index levels are points, separate from USD share prices.
CREATE TABLE IF NOT EXISTS market_index_bars (
    symbol TEXT NOT NULL,
    interval TEXT NOT NULL CHECK(interval IN ('1d','1h')),
    epoch INTEGER NOT NULL,
    session TEXT NOT NULL,
    timezone TEXT NOT NULL,
    close REAL NOT NULL CHECK(close>0),
    open REAL, high REAL, low REAL, volume INTEGER,
    source TEXT NOT NULL,
    PRIMARY KEY(symbol,interval,epoch)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS market_sessions ON market_index_bars(symbol,interval,session);

-- Local share prices are kept apart from benchmark points and US-only rankings.
CREATE TABLE IF NOT EXISTS world_stock_bars (
    symbol TEXT NOT NULL, interval TEXT NOT NULL CHECK(interval IN ('1d','1h')),
    epoch INTEGER NOT NULL, session TEXT NOT NULL, timezone TEXT NOT NULL,
    close REAL NOT NULL CHECK(close>0), open REAL, high REAL, low REAL,
    volume INTEGER, source TEXT NOT NULL, currency TEXT NOT NULL,
    PRIMARY KEY(symbol,interval,epoch)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS world_stock_sessions ON world_stock_bars(symbol,interval,session);
