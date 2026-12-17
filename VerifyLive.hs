module VerifyLive where
import qualified Main as Quality
import Numeric (readFloat)
import Data.List (sort, intercalate)
import System.Environment (getArgs)
import System.Exit (die)
import Text.Read (readMaybe)
import Text.Printf (printf)

-- Compare the decimal prices exactly, including values on either spread limit.
data Tick = Tick String Rational Rational Double

decimal :: Double -> Maybe Rational
decimal x | Quality.validClose x = case readFloat (show x) of
    [(value,"")] -> Just value
    _ -> Nothing
decimal _ = Nothing

parse :: String -> Either String Tick
parse line = case Quality.splitTabs line of
    [src,p,c,t] | Just price <- readMaybe p >>= decimal,
                  Just prev <- readMaybe c >>= decimal, Just time <- readMaybe t,
                  Quality.validClose time -> Right (Tick src price prev time)
    _ -> Left "Invalid or missing quote"

median :: [Rational] -> Rational
median xs = (ys!!1 + ys!!2)/2 where ys = sort xs

difference :: [Rational] -> Rational
difference xs = 100 * (maximum xs - minimum xs) / median xs

verify :: Double -> [Tick] -> Either String (Double,Double,Double)
verify now ticks
    | sort [s | Tick s _ _ _ <- ticks] /= ["Alpaca","Finnhub","Massive","Twelve Data"] = Left "Missing or duplicate provider"
    | maximum times > now+5 = Left "Future timestamp"
    | now - minimum times > 90 = Left "Stale quote"
    | maximum times - minimum times > 30 = Left "Mismatched quote times"
    | difference prev > 0.01 = Left (printf "Previous closes differ by %.6f%%" (fromRational (difference prev) :: Double))
    | spread > 0.10 = Left (printf "Prices differ by %.6f%%" (fromRational spread :: Double))
    | isInfinite change || isNaN change = Left "Invalid percentage change"
    | otherwise = Right (price,previous,fromRational spread)
    where prices = [p | Tick _ p _ _ <- ticks]
          prev = [c | Tick _ _ c _ <- ticks]
          times = [t | Tick _ _ _ t <- ticks]
          spread = difference prices
          price = fromRational (median prices)
          previous = fromRational (median prev)
          change = ((price-previous)/previous)*100

main :: IO ()
main = do
    args <- getArgs
    now <- case args of
        [s] | Just t <- readMaybe s, Quality.validClose t -> pure t
        _ -> die "Expected current epoch seconds"
    input <- getContents
    case traverse parse (lines input) >>= verify now of
        Left reason -> putStrLn ("Review\t" ++ reason)
        Right (price,prev,spread) -> putStrLn (intercalate "\t" ["Pass",show price,show prev,show spread])
