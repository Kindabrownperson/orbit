-- Compile the daily performance graph from the project's read-only SQLite view.
module Main where

import Data.Graph (buildG, topSort)
import Data.List (groupBy, intercalate, sortOn)
import Data.Ord (Down(..))
import qualified Data.Map.Strict as M
import System.Environment (getArgs)
import System.Exit (die)
import System.Process (readProcess)
import Text.Read (readMaybe)

data Quote = Quote { session, symbol, company :: String, close, move :: Double }
  deriving Show

split :: String -> [String]
split line = case break (=='\t') line of
    (v,[]) -> [v]
    (v,_:rest) -> v : split rest

parse :: String -> Maybe Quote
parse line = case split line of
    [d,s,c,p,r] -> do
        price <- readMaybe p
        pct <- readMaybe r
        if price > 0 && all (\v -> not (isNaN v || isInfinite v)) [price,pct]
          then Just (Quote d s c price pct) else Nothing
    _ -> Nothing

-- Equal returns share a vertex. Edges link consecutive distinct tiers only.
-- The output order also defines the directed edges for the Swift renderer.
rankDay :: [Quote] -> [(Int,Quote)]
rankDay quotes = [(rank,q) | i <- topSort graph, let (rank,qs) = tiers M.! i, q <- qs]
  where
    sorted = sortOn (\q -> (Down (move q),symbol q)) quotes
    groups = groupBy (\x y -> move x == move y) sorted
    ranks = scanl (+) 1 (map length groups)
    tiers = M.fromList (zip [0..] (zip ranks groups))
    n = length groups
    graph = buildG (0,n-1) [(i,i+1) | i <- [0..n-2]]

render :: (Int,Quote) -> String
render (rank,q) = intercalate "\t"
    [session q, symbol q, company q, show (close q), show (move q), show rank]

main :: IO ()
main = do
    args <- getArgs
    (database,query) <- case args of
        [db] -> pure (db,"SELECT trade_date, symbol, coalesce(company_name,symbol), close, change_pct FROM stock_daily_index WHERE previous_close > 0 AND close > 0 AND change_pct IS NOT NULL ORDER BY trade_date,symbol")
        [db,"--hourly"] -> pure (db,"SELECT start_et,symbol,company_name,close,change_pct FROM stock_hourly_week ORDER BY start_epoch,symbol")
        _ -> die "Usage: Orbit DATABASE [--hourly]"
    rows <- readProcess "/usr/bin/sqlite3" ["-readonly","-batch","-noheader","-separator","\t",database,query] ""
    quotes <- maybe (die "Invalid stock_daily_index record") pure (traverse parse (lines rows))
    if null quotes then die "No paired closing prices" else
        mapM_ (putStrLn . render) $ concatMap rankDay $ groupBy (\a b -> session a == session b) quotes
