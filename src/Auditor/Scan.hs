module Auditor.Scan (Detection (..), scan, finish, scanWith) where

import Auditor.Changes (Change (..), Extractor, Side (..), withExtractors)
import Auditor.Config (Config, ledgerPath, modeOn, sourcePaths)
import Auditor.History (HistoryIssue (..), Pending (..), sourceCoverage)
import Auditor.Language (Observation (..), classifyChanges, ruleVersion)
import Auditor.Ledger
import Control.Exception (SomeAsyncException, SomeException, catchJust, fromException)
import Control.Monad (foldM, when)
import Data.Maybe (isJust)
import qualified Data.Set as Set
import qualified Database.SQLite.Simple as SQL

-- A successful classification may contain no eligible sides.
data Detection = Failed | Detected {detectedRule :: String, detectedRows :: [Observation]}

data Report = Report
  { unresolved :: !Integer,
    binaries :: !Int,
    excludedSides :: !Int,
    alreadyFinished :: !Int,
    problems :: !(Set.Set String)
  }

emptyReport :: Report
emptyReport = Report 0 0 0 0 Set.empty

problem :: String -> Report
problem message = emptyReport {problems = Set.singleton message}

combine :: Report -> Report -> Report
combine a b =
  Report
    { unresolved = unresolved a + unresolved b,
      binaries = binaries a + binaries b,
      excludedSides = excludedSides a + excludedSides b,
      alreadyFinished = alreadyFinished a + alreadyFinished b,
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
scan config = coordinate Nothing config withExtractors (classify config)

-- Scan one source for the last time. Later scans never read its repository.
finish :: Config -> String -> IO (Int, String)
finish config source
  | source `elem` map fst (sourcePaths config) = coordinate (Just source) config withExtractors (classify config)
  | otherwise = pure (1, "Unknown source ID. Use an id from the configuration. Nothing was scanned or recorded.")

classify :: Config -> String -> [Change] -> IO Detection
classify config _ changes = pure $ case classifyChanges config changes of
  Left _ -> Failed
  Right rows -> Detected ruleVersion rows

scanWith ::
  Config ->
  (FilePath -> String -> IO (Either String [Change])) ->
  (String -> [Change] -> IO Detection) ->
  IO (Int, String)
scanWith config extract = coordinate Nothing config (\_ use -> use (\path token -> fmap Just <$> extract path token))

coordinate ::
  Maybe String ->
  Config ->
  ([FilePath] -> (Extractor -> IO Report) -> IO Report) ->
  (String -> [Change] -> IO Detection) ->
  IO (Int, String)
coordinate target config prepare detect = catchJust synchronous run failure
  where
    run = withLedger (ledgerPath config) Scan $ \ledger ->
      render (isJust target) <$> foldM (accumulate (visit ledger)) emptyReport selected

    selected = [entry | entry <- sourcePaths config, maybe True (== fst entry) target]

    -- A finished source needs no repository, only the current mode policy.
    visit ledger entry@(source, _) = do
      finished <- Set.member source <$> finishedSources ledger
      if finished
        then emptyReport {alreadyFinished = 1} <$ reconcileDeclarations ledger source (modeOn config source)
        else scanSource ledger entry

    scanSource ledger (source, paths) = do
      -- An interruption must not leave an earlier success as current coverage.
      setScanStatus ledger source Incomplete
      (pending, issues) <- sourceCoverage False config ledger source paths
      let initial = emptyReport {problems = Set.fromList (map describe issues)}
      report <-
        if null pending
          then pure initial
          else prepare paths $ \extract ->
            foldM (accumulate (ingest ledger source paths extract)) initial pending
      -- Stored days and evidence stay authoritative even when the source is missing.
      reconcileDeclarations ledger source (modeOn config source)
      when (Set.null (problems report)) $
        if isJust target then finishSource ledger source else setScanStatus ledger source Complete
      pure report

    ingest ledger source paths extract (Pending token day agent) = do
      changes <- tryAliases extract token paths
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
    describe MissingBranch = "Selected branch missing from the first path. Check the source's branch setting and local refs."
    describe BranchFailure = "Selected branch or remote settings unreadable in the first path. Repair the local repository."
    describe HistoryFailure = "History incomplete. Check commit metadata and missing objects."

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

render :: Bool -> Report -> (Int, String)
render final report =
  ( code,
    unlines
      [ status,
        "Language rules " ++ ruleVersion,
        "Unresolved lines recorded this run: " ++ show (unresolved report),
        "Selected local branch only. Upstream history may be absent.",
        "Skipped binary entries: " ++ show (binaries report) ++ "; excluded changed file sides: " ++ show (excludedSides report),
        "Merge diffs skipped, including merge-only resolutions."
      ]
      ++ unlines footer
  )
  where
    (code, status) = case Set.toList (problems report) of
      []
        | not final -> (0, "Scan complete")
        | alreadyFinished report > 0 -> (0, "Source already finished. Its repository was not read.")
        | otherwise -> (0, "Final scan complete. Source finished.")
      errors -> (1, unwords ([if final then "Final scan incomplete. This run did not finish the source." else "Scan incomplete."] ++ errors ++ ["Retry after repair."]))
    footer
      | not final = ["Finished sources kept without reading repositories: " ++ show (alreadyFinished report) | alreadyFinished report > 0]
      | code == 0 =
        [ "This covers the selected history available locally. Upstream was not checked.",
          "Later scans skip this repository. Export now and confirm the finished state in a restored backup.",
          "The ledger keeps measurements only. It cannot restore code, other branches, stashes or uncommitted work."
        ]
      | otherwise = []

synchronous :: SomeException -> Maybe SomeException
synchronous err = case fromException err :: Maybe SomeAsyncException of
  Just _ -> Nothing
  Nothing -> Just err
