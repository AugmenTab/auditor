{-# LANGUAGE OverloadedStrings #-}

module SummaryAcceptance (main) where

import Auditor (SummaryVersion (V1))
import Auditor.Config (AgentCheck (..), Mode (..))
import Auditor.Language (Method (..), Observation (..), catalogRevision, ruleVersion)
import Auditor.Ledger
import Auditor.Summary (summaryJSON)
import Control.Monad (forM_, unless, when)
import Data.Aeson (Value (..), eitherDecode, object, (.=))
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy as BL
import Data.Time (fromGregorian)

summary :: Ledger -> IO BL.ByteString
summary = summaryJSON V1

root :: Int -> [Value] -> Value
root gaps rows =
  object
    [ "schemaVersion" .= (1 :: Int),
      "timezone" .= ("UTC" :: String),
      "definitions"
        .= object
          [ "activeDays" .= ("Distinct UTC author dates with nonzero language additions or deletions." :: String),
            "span" .= ("First and last active UTC dates, inclusive." :: String),
            "average" .= ("Active days divided by inclusive calendar years, including zero years and counting partial years once." :: String)
          ],
      "classification" .= object ["ruleVersion" .= ruleVersion, "catalogRevision" .= catalogRevision],
      "coverage" .= object ["incompleteSources" .= gaps, "limitation" .= ("Observed Git activity only. Missing observations do not establish inactivity." :: String)],
      "languages" .= rows
    ]

metrics :: Int -> Maybe (String, String) -> Maybe (Int, Int) -> [(Int, Int)] -> Integer -> Integer -> Value
metrics n dates avg years a d =
  object
    [ "activeDays" .= n,
      "span" .= maybe Null (\(x, y) -> object ["first" .= x, "last" .= y]) dates,
      "average" .= maybe Null (\(x, y) -> object ["numerator" .= x, "denominator" .= y]) avg,
      "yearly" .= [object ["year" .= y, "activeDays" .= k] | (y, k) <- years],
      "additions" .= a,
      "deletions" .= d
    ]

language :: String -> Value -> Value -> Value -> Value -> Value
language name total ind ai other =
  object
    ["language" .= name, "overall" .= total, "independent" .= ind, "ai-assisted" .= ai, "unassigned" .= other]

secrets :: [String]
secrets = ["ProjectMarker91", "PathMarker92", "PersonalMarker93", "cafe013579abcdef", "SourceMarker94", "MessageMarker95"]

verify :: Ledger -> Value -> IO ()
verify ledger expected = do
  bytes <- summary ledger
  forM_ secrets $ \s -> when (B.pack s `B.isInfixOf` BL.toStrict bytes) (fail ("private bytes leaked " ++ s))
  case eitherDecode bytes :: Either String Value of
    Left e -> fail ("independent Aeson decoding: " ++ e)
    Right actual -> unless (actual == expected) (fail ("full schema mismatch\nexpected " ++ show expected ++ "\nreceived " ++ show actual))

main :: IO ()
main = do
  let file = "/tmp/PathMarker92.sqlite"
      project = "ProjectMarker91/PathMarker92/PersonalMarker93@example.invalid"
      token = "cafe013579abcdef SourceMarker94 MessageMarker95"
      otherToken = token ++ " other"
      label = "Zλ雪🚀\"\\\n\t\r\x01"
      day = fromGregorian
      a = day 2021 12 31
      b = day 2023 1 1
      empty = metrics 0 Nothing Nothing [] 0 0
      one date year = metrics 1 (Just (date, date)) (Just (1, 1)) [(year, 1)]
      first = one "2021-12-31" 2021
      lastDay = one "2023-01-01" 2023
      total = metrics 2 (Just ("2021-12-31", "2023-01-01")) (Just (2, 3)) [(2021, 1), (2022, 0), (2023, 1)] 5000000003 10
      six = metrics 30 (Just ("2021-06-07", "2026-03-25")) (Just (5, 1)) [(2021, 5), (2022, 0), (2023, 0), (2024, 0), (2025, 0), (2026, 25)] 30 0
      rows = [language "Rust" six empty empty six, language label total (first 5000000000 1) (first 3 2) (lastDay 0 7)]
  withLedger file Scan $ \l -> do
    verify l (root 0 [])
    let put s t date counts = recordCommit l (Activity s t date Unchecked Nothing "fixture" [Observation (Just lName) x y Extension | (lName, x, y) <- counts])
    put project token a [(label, 5000000000, 1)]
    put project token a [(label, 5000000000, 1)]
    put "PrivateOther" otherToken a [(label, 3, 2)]
    put project "delete" b [(label, 0, 7)]
    put project "zero" (day 2010 1 1) [("Zero", 0, 0), (label, 0, 0)]
    setDeclaration l project token Independent
    setDeclaration l "PrivateOther" otherToken AIAssisted
    forM_ ([day 2021 6 n | n <- [7 .. 11]] ++ [day 2026 3 n | n <- [1 .. 25]]) $ \date ->
      put project (show date) date [("Rust", 1, 0)]
    setScanStatus l project Incomplete
    setScanStatus l "PrivateOther" Complete
  withLedger file Export $ \l -> do
    verify l (root 1 rows)
    setScanStatus l project Complete
    verify l (root 0 rows)
