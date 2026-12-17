SELECT a.symbol, c.company_name, b.trade_date AS previous_date, a.trade_date,
       100.0 * (a.close / b.close - 1) AS pct
FROM stock_daily a JOIN stock_daily b USING (symbol)
LEFT JOIN stock_companies c ON c.symbol=a.symbol
WHERE a.trade_date = (SELECT MAX(trade_date) FROM stock_daily
                      WHERE trade_date <= (SELECT as_of FROM cutoff))
  AND b.trade_date = (SELECT MAX(p.trade_date) FROM stock_daily p
                      WHERE p.trade_date < a.trade_date)
  AND b.close > 0
ORDER BY pct DESC, a.symbol;
