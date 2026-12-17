module Main where

import Data.Array.Unboxed (UArray, listArray, (!))
import Data.List (tails)
import Data.Int (Int64)
import System.Process (readProcess)
import System.Environment (getArgs)
import System.Exit (die)
import Text.Read (readMaybe)

-- Input: daily settlements for ONE expiry, oldest first, one price per line.
-- Forecast tomorrow's settlement using the mean of the last three daily moves.
-- Working in price points also allows zero and negative settlements.
forecast :: Double -> Double -> Double -> Double -> Double
forecast a b c d = d + ((b - a) + (c - b) + (d - c)) / 3

sample :: [Double]
sample = [100, 102, 101, 103, 104, 102, 105, 106]

finite :: Double -> Bool
finite x = not (isNaN x || isInfinite x)

priceAt :: (Int, String) -> Either String Double
priceAt (line, input) = case readMaybe input of
  Just price | finite price -> Right price
  _ -> Left ("Invalid settlement on line " ++ show line)

-- Each test window predicts its fifth price from its first four.
-- The baseline predicts that the next settlement equals the latest one.
report :: [Double] -> Either String String
report prices = case reverse prices of
  d:c:b:a:_ ->
    let prediction = forecast a b c d
        errors = [(abs (forecast w x y z - actual), abs (z - actual))
                 | w:x:y:z:actual:_ <- tails prices]
        count = length errors
        mean values = sum values / fromIntegral count
        scores = if count == 0 then [] else
                   [mean (map fst errors), mean (map snd errors)]
        fields = case scores of
          [model, baseline] -> show model ++ ",\"baseline_mae\":" ++ show baseline
          _ -> "null,\"baseline_mae\":null"
    in if all finite (prediction : scores)
       then Right ("{\"next_settlement\":" ++ show prediction
                   ++ ",\"test_sessions\":" ++ show count
                   ++ ",\"model_mae\":" ++ fields ++ "}")
       else Left "Calculation exceeded the numeric range."
  _ -> Left "Supply at least four daily settlements."

-- Bootstrap daily price changes with replacement. Each path starts at the
-- most recent settlement. Carry the RNG state forward between paths.
monteCarlo :: Int -> Int -> Integer -> [Double] -> Either String [Double]
monteCarlo paths days seed prices
  | paths < 1 || days < 1 = Left "Paths and days must be positive."
  | count < 1 = Left "Need at least two observed settlements."
  | not (all finite prices && all finite moves) = Left "Invalid price or price change."
  | all finite endpoints = Right endpoints
  | otherwise = Left "Simulation exceeded the numeric range."
  where
    moves = zipWith (-) (drop 1 prices) prices
    count = length moves
    changes = listArray (0, count - 1) moves :: UArray Int Double
    start = last prices
    -- Park-Miller generator, with state in [1, 2147483646].
    initial = fromInteger (seed `mod` 2147483646 + 1) :: Int64
    walk 0 price state = (price, state)
    walk remaining price state =
      let next = 48271 * state `mod` 2147483647
          index = fromInteger (toInteger (next - 1) * toInteger count `div` 2147483646)
          price' = price + changes ! index
      in price' `seq` walk (remaining - 1) price' next
    simulate 0 _ = []
    simulate remaining state =
      let (price, next) = walk days start state
      in price : simulate (remaining - 1) next
    endpoints = simulate paths initial

-- One SQLite statement reads a consistent snapshot, even during new inserts.
monteCarloFromDB :: FilePath -> String -> Int -> Int -> Integer -> IO (Integer, [Double])
monteCarloFromDB database source paths days seed = do
  let quote '\'' = "''"
      quote c = [c]
      sql = "SELECT run_id, printf('%!.17g',actual) FROM sessions WHERE run_id = "
            ++ "(SELECT run_id FROM runs WHERE source='" ++ concatMap quote source
            ++ "' ORDER BY run_id DESC LIMIT 1) AND actual IS NOT NULL ORDER BY session"
  output <- readProcess "sqlite3" ["-readonly", "-batch", "-noheader", "-separator", "|", database, sql] ""
  let parseRow row = case break (== '|') row of
        (run, '|':price) -> (,) <$> readMaybe run <*> readMaybe price
        _ -> Nothing
  case traverse parseRow (lines output) of
    Just rows@((run,_):_) -> do
      endpoints <- either (ioError . userError) pure (monteCarlo paths days seed (map snd rows))
      pure (run, endpoints)
    Just [] -> ioError (userError "No observed prices for that source.")
    Nothing -> ioError (userError "Unexpected SQLite result.")

main :: IO ()
main = do
  args <- getArgs
  case args of
    ["--mc-db", database, source, p, d, s] ->
      case (readMaybe p, readMaybe d, readMaybe s) of
        (Just paths, Just days, Just seed) -> do
          (run, endpoints) <- monteCarloFromDB database source paths days seed
          putStrLn ("{\"run_id\":" ++ show run ++ ",\"endpoints\":" ++ show endpoints ++ "}")
        _ -> die "Paths, days and seed must be integers."
    _ -> forecastMain args

forecastMain :: [String] -> IO ()
forecastMain args = do
  let (chart, inputs) = case args of
        "--chart":rest -> (True, rest)
        rest -> (False, rest)
  prices <- case inputs of
    ["--demo"] -> pure sample
    [] -> do
      input <- getContents
      either die pure (traverse priceAt (zip [1..] (lines input)))
    _ -> die "Usage: runghc Futures.hs --demo OR runghc Futures.hs < settlements.txt"
  summary <- either die pure (report prices)
  if chart then do
    let predictions = [forecast a b c d | a:b:c:d:_ <- tails prices]
    putStrLn ("{\"summary\":" ++ summary ++ ",\"prices\":" ++ show prices
              ++ ",\"predictions\":" ++ show predictions ++ "}")
  else putStrLn summary
