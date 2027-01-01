module Auditor.Scan (Detection (..), scan, scanWith) where

import Auditor.Changes (Change (..), Extractor, Side (..), withExtractors)
import Auditor.Config (Config, ledgerPath, modeOn, sourcePaths)
import Auditor.History (HistoryIssue (..), Pending (..), sourceCoverage)
import Auditor.Language (Observation (..), classifyChanges, ruleVersion)
import Auditor.Ledger
import Control.Exception (SomeAsyncException, SomeException, catchJust, fromException)
import Control.Monad (foldM, when)
import Data.List (nub)
import qualified Data.Set as Set
import qualified Database.SQLite.Simple as SQL

-- A successful classification may contain no eligible sides.
data Detection = Failed | Detected {detectedRule :: String, detectedRows :: [Observation]}

data Report = Report
  { unresolved :: !Integer,
    binaries :: !Int,
    excludedSides :: !Int,
    problems :: !(Set.Set String)
  }

emptyReport :: Report
emptyReport = Report 0 0 0 Set.empty

problem :: String -> Report
problem message = emptyReport {problems = Set.singleton message}

combine :: Report -> Report -> Report
combine a b =
  Report
    { unresolved = unresolved a + unresolved b,
      binaries = binaries a + binaries b,
      excludedSides = excludedSides a + excludedSides b,
      problems = Set.union (problems a) (problems b)
    }

-- Each eligible, non-excluded side produces exactly one observation.
coverage :: [Change] -> [Observation] -> Report
coverage changes rows =
  emptyReport
    { unresolved = sum [toInteger a + toInteger d | Observation Nothing a d _ <- rows],
      binaries = length [() | Binary {} <- changes],
      excludedSides = sides - length rows
    }
  where
    sides = length [() | TextChange old new <- changes, Just side <- [old, new], changedLines side > 0]

scan :: Config -> IO (Int, String)
scan config = coordinate config withExtractors detect
  where
    detect _ changes = pure $ case classifyChanges config changes of
      Left _ -> Failed
      Right rows -> Detected ruleVersion rows

scanWith ::
  Config ->
  (FilePath -> String -> IO (Either String [Change])) ->
  (String -> [Change] -> IO Detection) ->
  IO (Int, String)
scanWith config extract = coordinate config (\_ _ use -> use (\path token -> fmap Just <$> extract path token))

coordinate ::
  Config ->
  ([FilePath] -> Set.Set FilePath -> (Extractor -> IO Report) -> IO Report) ->
  (String -> [Change] -> IO Detection) ->
  IO (Int, String)
coordinate config prepare detect = catchJust synchronous run failure
  where
    run = withLedger (ledgerPath config) Scan $ \ledger ->
      render <$> foldM (accumulate (scanSource ledger)) emptyReport (sourcePaths config)

    scanSource ledger (source, paths) = do
      -- An interruption must not leave an earlier success as current coverage.
      setScanStatus ledger source Incomplete
      (pending, issues) <- sourceCoverage False config ledger source paths
      let active = Set.fromList (concatMap candidatePaths pending)
          initial = emptyReport {problems = Set.fromList (map describe issues)}
      report <-
        if null pending
          then pure initial
          else prepare (nub paths) active $ \extract ->
            foldM (accumulate (ingest ledger source extract)) initial pending
      -- Stored days and evidence stay authoritative even when the source is missing.
      reconcileDeclarations ledger source (modeOn config source)
      when (Set.null (problems report)) (setScanStatus ledger source Complete)
      pure report

    ingest ledger source extract (Pending token day agent aliases) = do
      changes <- tryAliases extract token aliases
      case changes of
        Left _ -> pure (problem "Historical object or diff unavailable. Restore missing objects locally.")
        Right Nothing -> pure emptyReport
        Right (Just inputs) -> do
          result <- detect token inputs
          case result of
            Detected version rows -> do
              recordCommit
                ledger
                Activity
                  { activitySource = source,
                    activityToken = token,
                    activityDay = day,
                    activityAgent = agent,
                    activityMode = modeOn config source agent day,
                    activityRule = version,
                    observations = rows
                  }
              pure (coverage inputs rows)
            Failed -> pure (problem "Classification failed. Check historical blobs and language rules.")

    tryAliases _ _ [] = pure (Left "No available clone")
    tryAliases extract token (path : rest) = do
      result <- extract path token
      case result of
        Left _ -> tryAliases extract token rest
        Right _ -> pure result

    describe MissingSource = "Source unavailable. Check configured repository paths and permissions."
    describe Shallow = "Shallow history. Provide a complete local clone."
    describe HistoryFailure = "History incomplete. Check local refs, commit metadata and missing objects."

    failure err = pure $ case fromException err of
      Just sql
        | SQL.sqlError sql `elem` [SQL.ErrorBusy, SQL.ErrorLocked] ->
          (1, "Ledger busy. Retry after the active operation finishes.")
      _ -> (1, "Scan failed. Check ledger access and retry.")

accumulate :: (a -> IO Report) -> Report -> a -> IO Report
accumulate action total item = do
  result <-
    catchJust
      synchronous
      (action item)
      (const (pure (problem "Scan operation failed. Check ledger access and local data.")))
  pure $! combine total result

render :: Report -> (Int, String)
render report =
  ( code,
    unlines
      [ status,
        "Language rules " ++ ruleVersion,
        "Unresolved lines recorded this run: " ++ show (unresolved report),
        "Local branches and local remote-tracking refs only. Upstream history may be absent.",
        "Skipped binary entries: " ++ show (binaries report) ++ "; excluded changed file sides: " ++ show (excludedSides report),
        "Merge diffs skipped, including merge-only resolutions."
      ]
  )
  where
    (code, status) = case Set.toList (problems report) of
      [] -> (0, "Scan complete")
      errors -> (1, unwords (["Scan incomplete."] ++ errors ++ ["Retry after repair."]))

synchronous :: SomeException -> Maybe SomeException
synchronous err = case fromException err :: Maybe SomeAsyncException of
  Just _ -> Nothing
  Nothing -> Just err
