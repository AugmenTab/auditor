module Auditor.Metrics
  ( Metrics (..),
    LanguageMetrics (..),
    fullLedgerMetrics,
    Activity (..),
    Group (..),
    assistedMetrics,
  )
where

import Auditor.Assistance (Assistance (..))
import Auditor.Config (Mode (..))
import Auditor.Ledger (Ledger, Status (..), foldAssisted, foldDaily, scanStatuses)
import Data.Int (Int64)
import Data.List (foldl')
import qualified Data.Map.Strict as Map
import Data.Maybe (isNothing)
import Data.Ratio ((%))
import qualified Data.Set as Set
import Data.Time (Day, toGregorian)

data Metrics = Metrics
  { activeDays :: Int,
    dateSpan :: Maybe (Day, Day),
    annualAverage :: Maybe Rational,
    annualDays :: [(Integer, Int)],
    additions :: Int64,
    deletions :: Int64
  }
  deriving (Eq, Show)

data LanguageMetrics = LanguageMetrics
  { overall :: Metrics,
    independent :: Metrics,
    aiAssisted :: Metrics,
    unassigned :: Metrics
  }
  deriving (Eq, Show)

data Totals = Totals !(Set.Set Day) !Int64 !Int64

combine :: Totals -> Totals -> Totals
combine (Totals days a d) (Totals other b e) = Totals (Set.union days other) (a + b) (d + e)

empty :: Totals
empty = Totals Set.empty 0 0

summarize :: Totals -> Metrics
summarize (Totals days added removed) = Metrics count range average annual added removed
  where
    Activity count range average annual = activity days

-- Dated measures alone. Churn belongs only to languages.
data Activity = Activity Int (Maybe (Day, Day)) (Maybe Rational) [(Integer, Int)]
  deriving (Eq, Show)

activity :: Set.Set Day -> Activity
activity days
  | Set.null days = Activity 0 Nothing Nothing []
  | otherwise = Activity count (Just (start, end)) (Just average) annual
  where
    count = Set.size days
    start = Set.findMin days
    end = Set.findMax days
    year day = let (y, _, _) = toGregorian day in y
    average = toInteger count % (year end - year start + 1)
    counts = Map.fromListWith (+) [(year day, 1) | day <- Set.toList days]
    annual = [(y, Map.findWithDefault 0 y counts) | y <- [year start .. year end]]

fullLedgerMetrics :: Ledger -> IO (Map.Map String LanguageMetrics, [String])
fullLedgerMetrics ledger = do
  totals <- foldDaily ledger Map.empty collect
  statuses <- scanStatuses ledger
  pure (Map.map report totals, [source | (source, Incomplete) <- statuses])
  where
    collect acc language mode day a d =
      Map.insertWith
        (Map.unionWith combine)
        language
        (Map.singleton mode (Totals (Set.singleton day) a d))
        acc
    report modes =
      let group key = summarize (Map.findWithDefault empty key modes)
       in LanguageMetrics
            (summarize (foldl' combine empty (Map.elems modes)))
            (group (Just Independent))
            (group (Just AIAssisted))
            (group Nothing)

-- A label, or Nothing when it is unknown, with the union of its dates.
data Group = Group
  { groupLabel :: Maybe String,
    groupActivity :: Activity,
    subgroups :: [Group]
  }
  deriving (Eq, Show)

-- AI-assisted activity overall, then by service, model and version. Each level
-- unions its own dates, since one day can belong to several branches.
assistedMetrics :: Ledger -> IO (Activity, [Group])
assistedMetrics ledger = do
  rows <- foldAssisted ledger Map.empty $ \acc found day ->
    Map.insertWith Set.union (maybe [Nothing] labels found) (Set.singleton day) acc
  pure (activity (Set.unions (Map.elems rows)), groups rows)
  where
    labels (Assistance name detail) = Just name : maybe [Nothing] (\(model, version) -> [Just model, version]) detail

-- Keys are label paths of one to three levels that end after an unknown label.
groups :: Map.Map [Maybe String] (Set.Set Day) -> [Group]
groups rows = [Group label (activity (Set.unions (Map.elems below))) (groups below) | (label, below) <- known ++ unknown]
  where
    (unknown, known) = span (isNothing . fst) (Map.toAscList branches)
    branches = Map.fromListWith (Map.unionWith Set.union) [(label, Map.singleton rest days) | (label : rest, days) <- Map.toList rows]
