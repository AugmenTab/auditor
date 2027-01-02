{-# LANGUAGE OverloadedStrings #-}

module LedgerAcceptance (main) where

import Auditor.Config (AgentCheck (..), Mode (..))
import Auditor.Language (Method (..), Observation (..))
import Auditor.Ledger
import Control.Exception (SomeException, bracket, displayException, try)
import Control.Monad (unless, void)
import Data.Char (toLower)
import Data.List (isInfixOf)
import qualified Data.Map.Strict as Map
import Data.Time (fromGregorian)
import qualified Database.SQLite.Simple as SQL
import System.Environment (setEnv)
import System.Timeout (timeout)

check :: String -> Bool -> IO ()
check label condition = unless condition (fail label)

expectFailure :: String -> IO a -> IO ()
expectFailure word action = do
  result <- try (void action) :: IO (Either SomeException ())
  case result of
    Left err -> check ("expected diagnostic containing " ++ word ++ ", got " ++ displayException err) (word `isInfixOf` map toLower (displayException err))
    Right _ -> fail ("expected rejection: " ++ word)

busy :: IO a -> IO ()
busy action = do
  result <- timeout 5000000 (expectFailure "busy" action)
  check "conflicting acquisition waited instead of reporting busy" (result == Just ())

path :: FilePath
path = "/tmp/private-repository-fixture/activity.sqlite"

other :: FilePath
other = "/tmp/other-ledger.sqlite"

raw :: (SQL.Connection -> IO a) -> IO a
raw = bracket (SQL.open path) SQL.close

version :: IO Int
version = raw $ \db -> do
  [SQL.Only n] <- SQL.query_ db "PRAGMA user_version"
  pure n

rowCounts :: IO [Int]
rowCounts = raw $ \db ->
  mapM
    ( \q -> do
        [SQL.Only n] <- SQL.query_ db q
        pure n
    )
    ["SELECT count(*) FROM commits", "SELECT count(*) FROM language_counts", "SELECT count(*) FROM classifications"]

a, b, c :: String
a = replicate 40 'a'
b = replicate 40 'b'
c = replicate 40 'c'

first, older, separate, emptyActivity :: Activity
first = Activity "sourceA" a (fromGregorian 2025 2 1) Unchecked Nothing "fixture" [Observation (Just "Haskell") 9 2 Extension]
older = Activity "sourceA" b (fromGregorian 2019 12 31) Unchecked Nothing "fixture" [Observation (Just "Haskell") 0 4 Extension]
separate = Activity "sourceB" a (fromGregorian 2025 2 1) Unchecked Nothing "fixture" [Observation (Just "HTML") 3 0 Extension]
emptyActivity = Activity "sourceA" c (fromGregorian 2020 1 1) Unchecked Nothing "fixture" []

verify :: Ledger -> [Activity] -> IO ()
verify db expected = do
  actual <- classificationHistory db
  -- Reports read one copy of a shared commit, here from the source that sorts first.
  let copies = Map.fromListWith min [(activityToken activity, activitySource activity) | activity <- expected]
      reported = [activity | activity <- expected, Map.lookup (activityToken activity) copies == Just (activitySource activity)]
      totals =
        Map.fromListWith
          (\(x, y) (u, v) -> (x + u, y + v))
          [(lang, (plus, minus)) | activity <- reported, Observation lang plus minus _ <- observations activity]
      rows = [Historical "fixture" lang "extension" plus minus | (lang, (plus, minus)) <- Map.toList totals]
  check ("unexpected ledger classifications: " ++ show actual) (actual == (0, rows))
  mapM_
    ( \activity ->
        completed db (activitySource activity) (activityToken activity)
          >>= check "missing expected completion"
    )
    expected

writeOne :: Ledger -> Activity -> IO ()
writeOne db activity = atomic db (recordCommit db activity)

main :: IO ()
main = do
  setEnv "GIT_AUTHOR_EMAIL" "private-example@invalid"
  setEnv "GIT_AUTHOR_NAME" "PRIVATE_SENTINEL"
  setEnv "GIT_COMMITTER_NAME" "import Network.Wai"
  withLedger path Scan $ \db -> do
    verify db []
    writeOne db first
    completed db "sourceA" a >>= check "missing completion"
    completed db "sourceB" a >>= check "completion leaked across logical sources" . not
    busy (withLedger path Scan (const (pure ())))
    busy (withLedger path Export (const (pure ())))
    withLedger other Scan $ \otherDb -> verify otherDb []
    verify db [first]
  initial <- version
  check "schema version missing" (initial > 0 && initial < 2147483647)
  withLedger path Export $ \db -> do
    busy (withLedger path Scan (const (pure ())))
    verify db [first]
  expectFailure "interrupted" $
    withLedger path Scan $ \db -> atomic db $ do
      recordCommit db older
      completed db "sourceA" b >>= check "completion not visible inside transaction"
      verify db [first, older]
      fail "interrupted" :: IO ()
  rowCounts >>= check "failed transaction left partial rows" . (== [1, 1, 1])
  withLedger path Export $ \db -> do
    verify db [first]
    completed db "sourceA" b >>= check "failed commit marked complete" . not
  withLedger path Scan $ \db -> do
    writeOne db older
    writeOne db separate
    writeOne db emptyActivity
    writeOne db first
    writeOne db (Activity "sourceA" a (fromGregorian 2025 2 1) Unchecked Nothing "fixture" [Observation (Just "Haskell") 999 999 Extension])
    completed db "sourceA" c >>= check "empty activity was not completed"
    setDeclaration db "sourceA" a Independent
    setScanStatus db "sourceA" Complete
    verify db [first, older, separate, emptyActivity]
  rowCounts >>= check "duplicate or missing persisted rows" . (== [4, 3, 3])
  withLedger path Export $ \db -> do
    verify db [first, older, separate, emptyActivity]
    declarations db >>= check "declaration lost" . elem ("sourceA", a, "independent")
    scanStatuses db >>= check "scan status lost" . elem ("sourceA", Complete)
    completed db "sourceA" b >>= check "retry completion lost"
  version >>= check "reopen changed current version" . (== initial)
  raw $ \db -> SQL.execute_ db "PRAGMA user_version = 2147483647"
  expectFailure "version" (withLedger path Scan (const (pure ())))
  version >>= check "future schema version overwritten" . (== 2147483647)
  rowCounts >>= check "future schema was reset" . (== [4, 3, 3])
  raw $ \db -> SQL.execute_ db (fromStringQuery initial)
  withLedger path Export $ \db -> verify db [first, older, separate, emptyActivity]
  where
    fromStringQuery n = SQL.Query (read (show ("PRAGMA user_version = " ++ show n)))
