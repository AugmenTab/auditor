module Auditor.Scan (Detection(..), scan, scanWith) where

import Auditor.Changes (Change(..), Side(..), Extractor, withExtractors)
import Auditor.Config (Config, ledgerPath, modeOn, sourcePaths)
import Auditor.History (sourceCoverage, Pending(..), HistoryIssue(..))
import Auditor.Language (classifyChanges, ruleVersion, Observation(..))
import Data.IORef
import Data.List (nub)
import Auditor.Ledger
import Control.Exception (SomeAsyncException, SomeException, catchJust, fromException)
import Control.Monad (forM, when)
import qualified Database.SQLite.Simple as SQL

-- A successful classification may contain no eligible sides.
data Detection = Failed | Detected { detectedRule :: String, detectedRows :: [Observation] }

data Coverage = Coverage !Integer !Int !Int

scan :: Config -> IO (Int, String)
scan config = do
  coverage <- newIORef (Coverage 0 0 0)
  (code, report) <- coordinate config withExtractors (detect coverage)
  Coverage unresolved binaries excludedSides <- readIORef coverage
  pure (code, unlines [report, "Language rules " ++ ruleVersion,
    "Unresolved lines examined this run: " ++ show unresolved,
    "Local branches and local remote-tracking refs only. Upstream history may be absent.",
    "Skipped binary entries: " ++ show binaries ++ "; excluded changed file sides: " ++ show excludedSides,
    "Merge diffs skipped, including merge-only resolutions."])

  where
    detect coverage _ changes = case classifyChanges config changes of
      Left _ -> pure Failed
      Right rows -> do
        -- Classification returns one row per non-excluded changed side,
        -- including a row for each inconclusive result.
        let sides = length [() | TextChange old new <- changes, Just side <- [old,new], changedLines side > 0]
            binary = length [() | Binary{} <- changes]
            unknown = sum [toInteger a + toInteger d | Observation Nothing a d _ <- rows]
        modifyIORef' coverage $ \(Coverage linesSeen skipped excluded) ->
          Coverage (linesSeen + unknown) (skipped + binary) (excluded + sides - length rows)
        pure (Detected ruleVersion rows)

scanWith :: Config -> (FilePath -> String -> IO (Either String [Change]))
         -> (String -> [Change] -> IO Detection) -> IO (Int, String)
scanWith config extract = coordinate config (\_ use -> use (\path token -> fmap Just <$> extract path token))

coordinate :: Config -> ([FilePath] -> (Extractor -> IO [String]) -> IO [String])
           -> (String -> [Change] -> IO Detection) -> IO (Int, String)
coordinate config prepare detect = catchJust synchronous run failure
  where
    run = withLedger (ledgerPath config) Scan $ \ledger -> do
      results <- forM (sourcePaths config) $ \(source, paths) -> isolate $ do
        -- An interruption must not leave an earlier success as current coverage.
        setScanStatus ledger source "incomplete"
        (pending, issues) <- sourceCoverage False config ledger source paths
        let active = nub (concatMap candidatePaths pending)
        outcomes <- if null pending then pure [] else prepare active (process ledger source pending)
        -- Stored days remain authoritative even when the source is missing.
        reconcileDeclarations ledger source (modeOn config source)
        let problems = map describe issues ++ outcomes
        when (null problems) (setScanStatus ledger source "complete")
        pure problems
      pure $ case nub (concat results) of
        [] -> (0, "Scan complete")
        problems -> (1, unwords (["Scan incomplete."] ++ problems ++ ["Retry after repair."]))

    process ledger source pending extract = fmap concat $ forM pending $ \(Pending token day aliases) -> isolate $ do
      changes <- tryAliases extract token aliases
      case changes of
        Left _ -> pure ["Historical object or diff unavailable. Restore missing objects locally."]
        Right Nothing -> pure []
        Right (Just inputs) -> do
          result <- detect token inputs
          case result of
            Detected version rows -> do
              recordCommit ledger (Activity source token day version rows)
              pure []
            _ -> pure ["Classification failed. Check historical blobs and language rules."]

    tryAliases _ _ [] = pure (Left "No available clone")
    tryAliases extract token (path:rest) = do
      result <- extract path token
      case result of
        Left _ -> tryAliases extract token rest
        Right _ -> pure result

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
