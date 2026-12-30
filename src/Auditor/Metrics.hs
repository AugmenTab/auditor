module Auditor.Metrics (Metrics(..), LanguageMetrics(..), fullLedgerMetrics) where

import Auditor.Ledger (Activity(..), Ledger, activities, declarations, scanStatuses)
import Data.Int (Int64)
import Data.List (foldl')
import qualified Data.Map.Strict as Map
import Data.Ratio ((%))
import qualified Data.Set as Set
import Data.Time (Day, toGregorian)

data Metrics = Metrics
  { activeDays :: Int
  , dateSpan :: Maybe (Day, Day)
  , annualAverage :: Maybe Rational
  , annualDays :: [(Integer, Int)]
  , additions :: Int64
  , deletions :: Int64
  } deriving (Eq, Show)

data LanguageMetrics = LanguageMetrics
  { overall :: Metrics
  , independent :: Metrics
  , aiAssisted :: Metrics
  , unassigned :: Metrics
  } deriving (Eq, Show)

data Totals = Totals !(Set.Set Day) !Int64 !Int64

combine :: Totals -> Totals -> Totals
combine (Totals days a d) (Totals other b e) = Totals (Set.union days other) (a+b) (d+e)

empty :: Totals
empty = Totals Set.empty 0 0

summarize :: Totals -> Metrics
summarize (Totals days added removed)
  | Set.null days = Metrics 0 Nothing Nothing [] 0 0
  | otherwise = Metrics count (Just (start,end)) (Just average) annual added removed
  where
    count = Set.size days
    start = Set.findMin days
    end = Set.findMax days
    year day = let (y,_,_) = toGregorian day in y
    average = toInteger count % (year end - year start + 1)
    counts = Map.fromListWith (+) [(year day,1) | day <- Set.toList days]
    annual = [(y, Map.findWithDefault 0 y counts) | y <- [year start .. year end]]

fullLedgerMetrics :: Ledger -> IO (Map.Map String LanguageMetrics, [String])
fullLedgerMetrics ledger = do
  records <- activities ledger
  labels <- declarations ledger
  statuses <- scanStatuses ledger
  let modes = Map.fromList [((s,t),mode) | (s,t,mode) <- labels]
      totals = Map.fromListWith (Map.unionWith combine)
        [(language, Map.singleton mode (Totals (Set.singleton day) a d))
        | Activity s t day rows _ <- records
        , let mode = Map.findWithDefault "unassigned" (s,t) modes
        , (language,a,d) <- rows, a /= 0 || d /= 0]
      report groups =
        let group key = summarize (Map.findWithDefault empty key groups)
        in LanguageMetrics (summarize (foldl' combine empty (Map.elems groups)))
             (group "independent") (group "ai-assisted") (group "unassigned")
  pure (Map.map report totals, [source | (source,"incomplete") <- statuses])
