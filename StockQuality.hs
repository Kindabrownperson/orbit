-- Usage: runghc StockQuality.hs futures.sqlite3
-- Each audit emits its function name, status, ticker, session and explanation.
module Main where
import Control.Monad (forM_)
import Data.List (groupBy, intercalate, sortOn)
import qualified Data.Map.Strict as M
import Data.Maybe (mapMaybe)
import qualified Data.Set as S
import Data.Time (Day, defaultTimeLocale, parseTimeM)
import System.Environment (getArgs)
import System.Exit (die)
import System.Process (readProcess)
import Text.Read (readMaybe)

type Key = (String, String)
data Quote = Quote { ticker :: String, day :: String, close :: Maybe Double,
                     named :: Bool, indexed :: Bool, priorDay :: String,
                     priorClose :: Maybe Double, change :: Maybe Double } deriving Show
data Market = Market { rows :: [Quote], byTicker :: M.Map String [Quote],
                       previous :: M.Map String String, prices :: M.Map Key (Maybe Double) }
type Finding = (String, String, String)
type Audit = Market -> [Finding]

splitTabs :: String -> [String]
splitTabs s = case break (=='\t') s of
    (a, []) -> [a]
    (a, _:rest) -> a : splitTabs rest

parseQuote :: String -> IO Quote
parseQuote line = case splitTabs line of
    [s,d,c,n,i,p,b,r] -> pure (Quote s d (readMaybe c) (n=="1") (i=="1") p (readMaybe b) (readMaybe r))
    _ -> die "Unexpected stock index column count"

market :: [Quote] -> Market
market rs = Market rs groups predecessors raw
  where
    groups = M.map (sortOn day) $ M.fromListWith (++) [(ticker q,[q]) | q <- rs]
    dates = S.toAscList (S.fromList (map day rs))
    predecessors = M.fromList (zip (drop 1 dates) dates)
    raw = M.fromList [((ticker q,day q),close q) | q <- rs]

issue :: Quote -> String -> Finding
issue q message = (ticker q,day q,message)

validClose :: Double -> Bool
validClose x = x > 0 && not (isNaN x || isInfinite x)

near :: Double -> Double -> Bool
near a b = abs (a-b) <= 1e-8 * max 1 (max (abs a) (abs b))

matches :: Maybe Double -> Maybe Double -> Bool
matches Nothing Nothing = True
matches (Just a) (Just b) = near a b
matches _ _ = False

expectedPrior :: Market -> Quote -> Maybe Double
expectedPrior m q = do
    d <- M.lookup (day q) (previous m)
    M.lookup (ticker q,d) (prices m) >>= id

validSessionDates, positiveCloses, knownCompanies, uniqueTickerDays, indexedQuotes,
    sessionCoverage, priorSessionDates, priorSessionCloses, dailyChanges, compoundedChanges :: Audit

validSessionDates m = [issue q "Invalid ISO trading date" | q <- rows m,
    let parsed = parseTimeM True defaultTimeLocale "%F" (day q) :: Maybe Day,
    fmap show parsed /= Just (day q)]
positiveCloses m = [issue q "Closing price must be positive and finite" | q <- rows m,
    not (maybe False validClose (close q))]
knownCompanies m = [issue q "Company name missing" | q <- rows m, not (named q)]
uniqueTickerDays m = [issue q "Repeated ticker and date" | (q:_:_) <- groups]
  where
    key q = (ticker q, day q)
    groups = groupBy (\a b -> key a == key b) (sortOn key (rows m))
indexedQuotes m = [issue q "Closing price absent or different in SQL index" | q <- rows m, not (indexed q)]
sessionCoverage m = [(s,d,"No close on a session present for other stocks") |
    (s,qs) <- M.toList (byTicker m), let dates = S.fromList (map day qs),
    d <- S.toList (S.difference allDays dates), d >= S.findMin dates, d <= S.findMax dates]
  where allDays = S.fromList (map day (rows m))
priorSessionDates m = [issue q "Incorrect preceding market session" | q <- rows m,
    priorDay q /= M.findWithDefault "" (day q) (previous m)]
priorSessionCloses m = [issue q "Previous close differs from source row" | q <- rows m,
    not (matches (priorClose q) (expectedPrior m q))]
dailyChanges m = [issue q "Percent change differs from independent calculation" | q <- rows m,
    let expected = do { old <- expectedPrior m q; new <- close q;
                        if validClose old && validClose new then Just (100*(new-old)/old) else Nothing },
    not (matches expected (change q))]
compoundedChanges m = concatMap check (M.elems (byTicker m))
  where
    check (first:rest@(_:_)) =
        let lastRow = last rest
            factors = mapMaybe (fmap (\r -> 1+r/100) . change) rest
            expected = (/) <$> close lastRow <*> close first
        in [issue lastRow "Chained daily returns do not reconcile to endpoint closes" |
            length factors /= length rest || not (matches (Just (product factors)) expected)]
    check _ = []

audits :: [(String, String, Audit)]
audits = [("validSessionDates","Valid trading dates",validSessionDates),
          ("positiveCloses","Positive closing prices",positiveCloses),
          ("knownCompanies","Company names",knownCompanies),
          ("uniqueTickerDays","Unique ticker and date",uniqueTickerDays),
          ("indexedQuotes","Indexed closing prices",indexedQuotes),
          ("sessionCoverage","Trading session coverage",sessionCoverage),
          ("priorSessionDates","Previous session dates",priorSessionDates),
          ("priorSessionCloses","Previous closing prices",priorSessionCloses),
          ("dailyChanges","Daily percentage changes",dailyChanges),
          ("compoundedChanges","Compounded return reconciliation",compoundedChanges)]

main :: IO ()
main = do
    args <- getArgs
    db <- case args of { [file] -> pure file; _ -> die "Usage: runghc StockQuality.hs DATABASE" }
    let sql = unwords ["SELECT s.symbol,s.trade_date,s.close,length(trim(coalesce(c.company_name,'')))>0,",
                       "i.close IS s.close AND i.symbol IS NOT NULL,i.previous_date,i.previous_close,i.change_pct",
                       "FROM stock_daily s LEFT JOIN stock_companies c USING(symbol)",
                       "LEFT JOIN stock_daily_index i ON i.symbol=s.symbol AND i.trade_date=s.trade_date"]
    result <- readProcess "sqlite3" ["-readonly","-batch","-noheader","-separator","\t",db,sql] ""
    qs <- mapM parseQuote (lines result)
    if null qs then die "No stock prices to validate" else pure ()
    let m = market qs
    forM_ audits $ \(fn,label,audit) ->
        case audit m of
            [] -> putStrLn (intercalate "\t" [fn,label,"Pass","","",""])
            findings -> forM_ findings $ \(s,d,msg) ->
                putStrLn (intercalate "\t" [fn,label,"Review",s,d,msg])
