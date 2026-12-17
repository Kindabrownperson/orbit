module Main where

import Data.Char (isSpace)
import System.IO.Error (tryIOError)
import Data.Time (Day)
import System.Environment (getArgs)
import System.Exit (ExitCode(..), die)
import System.Process (readProcessWithExitCode)
import Text.Read (readMaybe)

-- Control states are finite. Rows and reports are data carried between stages.
data Stage = Scan | Fit String | Done String | Failed String

runStockModel :: FilePath -> Day -> Int -> Int -> IO String
runStockModel database day draws seed = walk Scan
  where
    walk (Done report) = pure report
    walk (Failed reason) = die reason
    walk Scan = advance "SQLite scan" scanRows acceptRows
    walk (Fit rows) = advance "SciPy fit and save" (fitRows rows) Done

    acceptRows rows
      | filter (not . isSpace) rows `elem` ["", "[]"] =
          Failed "No paired stock returns for the selected session."
      | otherwise = Fit rows

    advance label action next = do
      result <- tryIOError action
      walk $ case result of
        Left err -> Failed (label ++ ": " ++ show err)
        Right (ExitFailure _, _, message) -> Failed (label ++ ": " ++ message)
        Right (ExitSuccess, output, _) -> next output

    scanRows = do
      sql <- readFile "stock_scan.sql"
      let cutoff = "WITH cutoff(as_of) AS (VALUES ('" ++ show day ++ "')) "
      readProcessWithExitCode "sqlite3" ["-readonly", "-json", database, cutoff ++ sql] ""

    fitRows = readProcessWithExitCode "python3"
                ["stock_scan.py", database, show draws, show seed]

main :: IO ()
main = do
  args <- getArgs
  case args of
    [database, date, count, seedText]
      | Just day <- readMaybe date, Just draws <- readMaybe count, draws > 0,
        Just seed <- readMaybe seedText, seed >= 0, toInteger seed < 2^(32::Int) ->
          runStockModel database day draws seed >>= putStr
    _ -> die "Usage: runghc StockScan.hs DATABASE YYYY-MM-DD POSITIVE_DRAWS UINT32_SEED"
