module MetricsAcceptance (main) where

import Auditor.Config (AgentCheck (..), Mode (..))
import Auditor.Language (Method (..), Observation (..))
import Auditor.Ledger
import Auditor.Metrics (LanguageMetrics (LanguageMetrics), Metrics (..), fullLedgerMetrics)
import Control.Monad (forM_, unless)
import Data.Int (Int64)
import Data.List (sort)
import qualified Data.Map.Strict as Map
import Data.Ratio ((%))
import Data.Time (Day, fromGregorian)
import System.Environment (getArgs)

-- Metrics Int (Maybe (Day,Day)) (Maybe Rational) [(Integer,Int)] Int64 Int64
-- LanguageMetrics overall independent aiAssisted unassigned
readReport :: Ledger -> IO (Map.Map String LanguageMetrics, [String])
readReport = fullLedgerMetrics

check :: (Eq a, Show a) => String -> a -> a -> IO ()
check label expected actual =
  unless (expected == actual) $
    fail
      (label ++ " expected " ++ show expected ++ " but got " ++ show actual)

empty :: Metrics
empty = Metrics 0 Nothing Nothing [] 0 0

one :: Day -> Integer -> Int64 -> Int64 -> Metrics
one d y = Metrics 1 (Just (d, d)) (Just 1) [(y, 1)]

main :: IO ()
main = do
  [file] <- getArgs
  let d = fromGregorian
      a = d 2021 12 31
      b = d 2022 1 1
      c = d 2022 2 9
      put l s t day rows = recordCommit l (Activity s t day Unchecked Nothing "fixture" [Observation (Just lang) x y Extension | (lang, x, y) <- rows])
      allHs = Metrics 3 (Just (a, c)) (Just (3 % 2)) [(2021, 1), (2022, 2)] 12 10
      independent = Metrics 2 (Just (a, b)) (Just 1) [(2021, 1), (2022, 1)] 7 5
      ai = one a 2021 3 2
      unknown = one c 2022 2 3
      sparse =
        Metrics
          30
          (Just (d 2021 6 7, d 2026 3 25))
          (Just 5)
          [(2021, 5), (2022, 0), (2023, 0), (2024, 0), (2025, 0), (2026, 25)]
          30
          0
      python = one b 2022 0 8
      expected hs =
        Map.fromList
          [ ("Haskell", hs),
            ("Python", LanguageMetrics python python empty empty),
            ("Rust", LanguageMetrics sparse empty empty sparse)
          ]
      original = expected (LanguageMetrics allHs independent ai unknown)
  withLedger file Scan $ \l -> do
    readReport l >>= check "empty ledger" (Map.empty, [])
    put l "alpha" "root" a [("Haskell", 5, 1)]
    put l "alpha" "root" a [("Haskell", 5, 1)]
    put l "alpha" "second" a [("Haskell", 2, 0)]
    put l "beta" "other root" a [("Haskell", 3, 2)]
    put l "alpha" "delete" b [("Haskell", 0, 4), ("Python", 0, 8)]
    put l "beta" "later" c [("Haskell", 2, 3)]
    put l "alpha" "rename" (d 2019 4 9) [("Haskell", 0, 0), ("Zero", 0, 0)]
    put l "beta" "empty" (d 2027 1 1) []
    forM_ ["root", "second", "delete"] $ \t -> setDeclaration l "alpha" t Independent
    setDeclaration l "beta" "other root" AIAssisted
    forM_ ([d 2021 6 n | n <- [7 .. 11]] ++ [d 2026 3 n | n <- [1 .. 25]]) $ \day ->
      put l "alpha" (show day) day [("Rust", 1, 0)]
    setScanStatus l "alpha" Complete
    setScanStatus l "beta" Incomplete
    (rows, gaps) <- readReport l
    check "distinct dates, mode unions, churn, zero years and empty modes" original rows
    check "coverage" ["beta"] (sort gaps)
  withLedger file Export $ \l -> do
    readReport l >>= check "archived activity and coverage" (original, ["beta"])
    setScanStatus l "beta" Complete
    readReport l >>= check "coverage repaired" (original, [])
    reconcileDeclarations l "beta" (\_ day -> if day == a then Just Independent else Nothing)
    let combined = Metrics 2 (Just (a, b)) (Just 1) [(2021, 1), (2022, 1)] 10 7
    readReport l >>= check "relabel retained source without Git" (expected (LanguageMetrics allHs combined empty unknown), [])
