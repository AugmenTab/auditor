module Auditor.Scan (Detection(..), scan, scanWith) where

import Auditor.Changes (Change(..), extractNonMerge)
import Auditor.Config (Config, Mode(..), ledgerPath, modeOn, sourcePaths)
import Auditor.History (sourceCoverage, HistoryIssue(..))
import Auditor.Language (classifyChanges, ruleVersion)
import Data.IORef
import Data.List (nub)
import qualified Data.Map.Strict as Map
import Auditor.Ledger
import Control.Exception (SomeAsyncException, SomeException, catchJust, fromException)
import Control.Monad (forM, when)
import Data.Int (Int64)
import qualified Database.SQLite.Simple as SQL

-- Nothing means unavailable or unfinished. Just [] is a complete result.
data Detection = Detection (Maybe [(String, Int64, Int64)]) (Maybe [(String, String)])

data Coverage = Coverage !Integer !Int !Int

scan :: Config -> IO (Int, String)
scan config = do
  coverage <- newIORef (Coverage 0 0 0)
  (code, report) <- coordinate config extractNonMerge (detect coverage)
  Coverage unresolved binaries excludedSides <- readIORef coverage
  pure (code, unlines [report, "Language rules " ++ ruleVersion,
    "Unresolved lines examined this run: " ++ show unresolved,
    "Local branches and local remote-tracking refs only. Upstream history may be absent.",
    "Skipped binary entries: " ++ show binaries ++ "; excluded changed file sides: " ++ show excludedSides,
    "Merge diffs skipped, including merge-only resolutions."])

  where
    detect coverage _ changes = case classifyChanges config changes of
      Left _ -> pure (Detection Nothing Nothing)
      Right rows -> do
        -- Classification returns one row per non-excluded changed side,
        -- including a row for each inconclusive result.
        let sides = length [n | Change _ _ (Just (a,d)) _ _ _ _ <- changes, n <- [a,d], n > 0]
            binary = length [() | Change _ _ Nothing _ _ _ _ <- changes]
            unknown = sum [toInteger a + toInteger d | (Nothing,a,d,_,_) <- rows]
        modifyIORef' coverage $ \(Coverage linesSeen skipped excluded) ->
          Coverage (linesSeen + unknown) (skipped + binary) (excluded + sides - length rows)
        pure (Detection (Just (counts rows)) (Just []))
    counts rows = [(lang,a,d) | (lang,(a,d)) <- Map.toList totals]
      where
        totals = Map.fromListWith add
          [(lang,(fromIntegral a,fromIntegral d)) | (Just lang,a,d,_,_) <- rows]
        add (a,d) (b,e) = (a+b,d+e)

scanWith :: Config -> (FilePath -> String -> IO (Either String [Change]))
         -> (String -> [Change] -> IO Detection) -> IO (Int, String)
scanWith config extract = coordinate config (\path token -> fmap Just <$> extract path token)

coordinate :: Config -> (FilePath -> String -> IO (Either String (Maybe [Change])))
           -> (String -> [Change] -> IO Detection) -> IO (Int, String)
coordinate config extract detect = catchJust synchronous run failure
  where
    run = withLedger (ledgerPath config) Scan $ \ledger -> do
      results <- forM (sourcePaths config) $ \(source, paths) -> isolate $ do
        -- An interruption must not leave an earlier success as current coverage.
        setScanStatus ledger source "incomplete"
        (pending, issues) <- sourceCoverage False config ledger source paths
        outcomes <- forM pending $ \(path, token, day) -> isolate $ do
          changes <- extract path token
          case changes of
            Left _ -> pure ["Historical object or diff unavailable. Restore missing objects locally."]
            Right Nothing -> pure []
            Right (Just inputs) -> do
              result <- detect token inputs
              case result of
                Detection (Just counts) (Just evidence) -> do
                  recordCommit ledger (Activity source token day counts evidence)
                  pure []
                _ -> pure ["Classification failed. Check historical blobs and language rules."]
        -- Stored days remain authoritative even when the source is missing.
        reconcileDeclarations ledger source (fmap modeName . modeOn config source)
        let problems = map describe issues ++ concat outcomes
        when (null problems) (setScanStatus ledger source "complete")
        pure problems
      pure $ case nub (concat results) of
        [] -> (0, "Scan complete")
        problems -> (1, unwords (["Scan incomplete."] ++ problems ++ ["Retry after repair."]))

    modeName Independent = "independent"
    modeName AIAssisted = "ai-assisted"

    describe MissingSource = "Source unavailable. Check configured repository paths and permissions."
    describe Shallow = "Shallow history. Provide a complete local clone."
    describe HistoryFailure = "History incomplete. Check local refs, commit metadata and missing objects."

    failure err = pure $ case fromException err of
      Just sql | SQL.sqlError sql `elem` [SQL.ErrorBusy, SQL.ErrorLocked] ->
        (1, "Ledger busy. Retry after the active operation finishes.")
      _ -> (1, "Scan failed. Check ledger access and retry.")

isolate :: IO [String] -> IO [String]
isolate action = catchJust synchronous action (const (pure ["Scan operation failed. Check ledger access and local data."]))

synchronous :: SomeException -> Maybe SomeException
synchronous err = case fromException err :: Maybe SomeAsyncException of
  Just _ -> Nothing
  Nothing -> Just err
