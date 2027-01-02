{-# LANGUAGE CApiFFI #-}
{-# LANGUAGE OverloadedStrings #-}

module Auditor.Ledger
  ( Ledger,
    Status (..),
    Operation (..),
    Activity (..),
    withLedger,
    backup,
    atomic,
    recordCommit,
    completed,
    completedTokens,
    foldDaily,
    foldAssisted,
    Historical (..),
    classificationHistory,
    setDeclaration,
    reconcileDeclarations,
    declarations,
    setScanStatus,
    scanStatuses,
    finishSource,
    finishedSources,
  )
where

import Auditor.Assistance (Assistance (..))
import Auditor.Config (AgentCheck (..), Mode (..), modeName, parseMode)
import Auditor.Language (Observation (..), methodName)
import Auditor.Ledger.Schema
import Control.Exception (bracket, mask, onException, throwIO)
import Control.Monad (forM_, unless, when)
import Data.ByteString (useAsCString)
import Data.IORef (newIORef)
import Data.Int (Int64)
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe)
import qualified Data.Set as Set
import Data.Text (pack, unpack)
import Data.Text.Encoding (encodeUtf8)
import Data.Time (Day)
import Database.Beam
import Database.Beam.Backend.SQL.BeamExtensions
import Database.Beam.Sqlite (runBeamSqlite)
import qualified Database.SQLite.Simple as SQL
import Database.SQLite.Simple.Internal (Connection (..))
import Database.SQLite3.Bindings.Types (CDatabase, CError (..), Error (..), decodeError)
import Database.SQLite3.Direct (Database (..), close)
import Foreign.C.String (CString)
import Foreign.C.Types (CInt (..))
import Foreign.Marshal.Alloc (alloca)
import Foreign.Ptr (Ptr, nullPtr)
import Foreign.Storable (peek, poke)
import System.Directory (getFileSize, makeAbsolute)

newtype Ledger = Ledger SQL.Connection

data Status = Complete | Incomplete deriving (Eq)

data Operation = Scan | Export

data Activity = Activity
  { activitySource :: String,
    activityToken :: String,
    activityDay :: Day,
    activityAgent :: AgentCheck,
    activityMode :: Maybe Mode,
    activityRule :: String,
    observations :: [Observation]
  }
  deriving (Eq, Show)

foreign import capi "sqlite3.h sqlite3_open_v2" openFlagged :: CString -> Ptr (Ptr CDatabase) -> CInt -> CString -> IO CInt

foreign import capi "sqlite3.h value SQLITE_OPEN_READONLY" readOnly :: CInt

foreign import capi "sqlite3.h value SQLITE_OPEN_READWRITE" readWrite :: CInt

-- Open a database that must already exist. SQLite never creates one under
-- these flags, and they need no URI filename, which some builds leave off.
withExisting :: CInt -> FilePath -> (SQL.Connection -> IO a) -> IO a
withExisting flags path = bracket open SQL.close
  where
    open = useAsCString (encodeUtf8 (pack path)) $ \name -> alloca $ \slot -> do
      poke slot nullPtr
      result <- decodeError . CError <$> openFlagged name slot flags nullPtr
      database <- Database <$> peek slot
      case result of
        ErrorOK -> Connection database <$> newIORef 0
        -- SQLite can return a handle that needs closing even after a failure.
        _ -> close database >> throwIO (SQL.SQLError result "Cannot open ledger" "")

-- Use the scoped connection sequentially within the callback.
withLedger :: FilePath -> Operation -> (Ledger -> IO a) -> IO a
withLedger file Scan action = SQL.withConnection file $ \conn -> do
  SQL.execute_ conn "PRAGMA foreign_keys = ON"
  exclusive conn (migrate conn)
  action (Ledger conn)
withLedger file Export action = do
  path <- makeAbsolute file
  size <- getFileSize path
  unless (size > 0) (fail "Empty ledger")
  -- Closing a writable WAL connection can checkpoint an unrelated database.
  -- Reject unknown formats read-only, then recheck under the operation lock.
  withExisting readOnly path checkVersion
  withExisting readWrite path $ \conn -> do
    mode <- SQL.query_ conn "PRAGMA journal_mode" :: IO [SQL.Only String]
    case mode of
      -- Reserve the WAL writer while VACUUM runs outside a transaction.
      [SQL.Only "wal"] -> SQL.withExclusiveTransaction conn $ do
        validateExport conn
        withExisting readWrite path (action . Ledger)
      _ -> do
        exclusive conn (validateExport conn)
        action (Ledger conn)

exclusive :: SQL.Connection -> IO () -> IO ()
exclusive conn prepare = do
  [SQL.Only "exclusive"] <- SQL.query_ conn "PRAGMA locking_mode = EXCLUSIVE" :: IO [SQL.Only String]
  SQL.withExclusiveTransaction conn prepare

backup :: Ledger -> FilePath -> IO ()
backup (Ledger conn) path = SQL.execute conn "VACUUM INTO ?" (SQL.Only path)

-- A savepoint also works as a standalone transaction. Releasing after
-- ROLLBACK TO lets callers catch a failure and retry on the same connection.
atomic :: Ledger -> IO a -> IO a
atomic (Ledger conn) action = mask $ \restore -> do
  let release = SQL.execute_ conn "RELEASE ledger_write"
      rollback = SQL.execute_ conn "ROLLBACK TO ledger_write" >> release
  SQL.execute_ conn "SAVEPOINT ledger_write"
  (restore action <* release) `onException` rollback

-- A commit row is the completion marker, even for an empty classification.
completed :: Ledger -> String -> String -> IO Bool
completed ledger source token = Set.member token <$> completedTokens ledger source

completedTokens :: Ledger -> String -> IO (Set.Set String)
completedTokens (Ledger conn) source = runBeamSqlite conn $ do
  tokens <- runSelectReturningList $
    select $ do
      row <- all_ (dbCommits schema)
      guard_ (commitSource row ==. val_ (pack source))
      pure (commitToken row)
  pure (Set.fromList (map unpack tokens))

-- Forks and projects built on each other share commits under the same ID. The
-- ledger keeps every copy, and reports read one. Copies recorded at different
-- times can hold different evidence, so one with language activity comes first,
-- then the first source ID in SQLite's text order. The chosen copy alone
-- supplies the churn, mode, services and provenance.
counted :: SQL.Query
counted =
  "WITH counted AS (SELECT source, token, day FROM (\
  \SELECT source, token, day, row_number() OVER (PARTITION BY token ORDER BY EXISTS (\
  \SELECT 1 FROM language_counts l WHERE l.source = commits.source AND l.token = commits.token \
  \AND (additions>0 OR deletions>0)) DESC, source) AS choice FROM commits) WHERE choice = 1) "

-- SQLite groups before returning rows. Neither commit IDs nor dormant
-- evidence need to enter the report, and mode overlaps remain distinct.
foldDaily :: Ledger -> a -> (a -> String -> Maybe Mode -> Day -> Int64 -> Int64 -> a) -> IO a
foldDaily (Ledger conn) initial step = SQL.fold_
  conn
  ( counted
      <> "SELECT language, mode, day, sum(additions), sum(deletions) \
         \FROM counted JOIN language_counts USING(source,token) \
         \LEFT JOIN declarations USING(source,token) WHERE additions>0 OR deletions>0 \
         \GROUP BY language,mode,day"
  )
  initial
  $ \acc (lang, raw, day, plus, minus) -> do
    mode <- traverse parseMode raw
    pure $! step acc lang mode day plus minus

-- Dates of effectively AI-assisted commits with language churn, once for each
-- recognized service. Nothing means that no service is known.
foldAssisted :: Ledger -> a -> (a -> Maybe Assistance -> Day -> a) -> IO a
foldAssisted (Ledger conn) initial step = do
  [SQL.Only version] <- SQL.query_ conn "PRAGMA user_version" :: IO [SQL.Only Int]
  let credits
        | version < 4 = "SELECT DISTINCT NULL, NULL, NULL, day FROM counted"
        | otherwise =
          "SELECT DISTINCT service, nullif(model,''), nullif(version,''), day \
          \FROM counted LEFT JOIN service_credits USING(source,token)"
      assisted =
        " JOIN declarations USING(source,token) WHERE mode = ? AND EXISTS (SELECT 1 FROM language_counts l \
        \WHERE l.source = counted.source AND l.token = counted.token AND (additions>0 OR deletions>0))"
  SQL.fold conn (counted <> credits <> assisted) (SQL.Only (modeName AIAssisted)) initial $
    \acc (label, model, version', day) ->
      pure $! step acc (fmap (\name -> Assistance name ((,) <$> model <*> pure version')) label) day

recordCommit :: Ledger -> Activity -> IO ()
recordCommit ledger@(Ledger conn) activity = atomic ledger $ do
  runBeamSqlite conn $ do
    runInsert $
      insertOnConflict
        (dbSources schema)
        (insertValues [Source s Nothing])
        anyConflict
        onConflictDoNothing
    runInsert $
      insertOnConflict
        (dbCommits schema)
        (insertValues [Commit s t (activityDay activity)])
        anyConflict
        onConflictDoNothing
  inserted <- SQL.changes conn
  when (inserted > 0) $ do
    forM_ (activityMode activity) (setDeclaration ledger (activitySource activity) (activityToken activity))
    runBeamSqlite conn $ do
      -- A missing row means unchecked, never a negative result.
      runInsert $
        insert (dbCoAuthorChecks schema) $
          insertValues [Check s t (agent /= NoMatch) | let agent = activityAgent activity, agent /= Unchecked]
      runInsert $
        insert (dbServiceCredits schema) $
          insertValues
            [ Credit s t (pack name) (maybe "" (pack . fst) detail) (pack (fromMaybe "" (snd =<< detail)))
              | Matched found <- [activityAgent activity],
                Assistance name detail <- Set.toList found
            ]
      runInsert $ insert (dbClassificationRuns schema) (insertValues [Run s t (pack (activityRule activity))])
      runInsert $
        insert (dbLanguageCounts schema) $
          insertValues
            [Count s t (pack lang) plus minus | (Just lang, (plus, minus)) <- totals observedLanguage]
      runInsert $
        insert (dbClassifications schema) $
          insertValues
            [ Classification s t (maybe "" pack lang) (pack (methodName origin)) plus minus
              | ((lang, origin), (plus, minus)) <- totals (\row -> (observedLanguage row, method row))
            ]
  where
    s = pack (activitySource activity)
    t = pack (activityToken activity)
    totals key =
      Map.toList $
        Map.fromListWith
          add
          [(key row, (addedLines row, removedLines row)) | row <- observations activity]
    add (a, d) (b, e) = (a + b, d + e)

data Historical = Historical
  { historicalRule :: String,
    historicalLanguage :: Maybe String,
    historicalMethod :: String,
    historicalAdded :: Int64,
    historicalDeleted :: Int64
  }
  deriving (Eq, Show)

classificationHistory :: Ledger -> IO (Int, [Historical])
classificationHistory (Ledger conn) = do
  [SQL.Only version] <- SQL.query_ conn "PRAGMA user_version" :: IO [SQL.Only Int]
  if version == 1
    then do
      [SQL.Only legacy] <- SQL.query_ conn "SELECT count(DISTINCT token) FROM commits"
      pure (legacy, [])
    else do
      [SQL.Only legacy] <-
        SQL.query_
          conn
          (counted <> "SELECT count(*) FROM counted LEFT JOIN classification_runs USING(source,token) WHERE rule IS NULL")
      rows <-
        SQL.query_
          conn
          ( counted
              <> "SELECT rule, nullif(language,''), method, sum(additions), sum(deletions) \
                 \FROM counted JOIN classifications USING(source,token) JOIN classification_runs USING(source,token) \
                 \GROUP BY rule,language,method ORDER BY rule,language,method"
          )
      pure (legacy, [Historical r l m a d | (r, l, m, a, d) <- rows])

setDeclaration :: Ledger -> String -> String -> Mode -> IO ()
setDeclaration (Ledger conn) source token mode =
  runBeamSqlite conn $
    runInsert $
      insertOnConflict
        (dbDeclarations schema)
        (insertValues [Declaration (pack source) (pack token) (pack (modeName mode))])
        (conflictingFields primaryKey)
        (onConflictUpdateInstead declarationMode)

-- Each commit resolves with its own retained evidence and UTC date.
reconcileDeclarations :: Ledger -> String -> (AgentCheck -> Day -> Maybe Mode) -> IO ()
reconcileDeclarations ledger@(Ledger conn) source resolve = atomic ledger $ do
  rows <-
    SQL.query
      conn
      "SELECT token, day, matched, mode FROM commits LEFT JOIN co_author_checks USING(source, token) \
      \LEFT JOIN declarations USING(source, token) WHERE source = ?"
      (SQL.Only source)
  forM_ rows $ \(token, day, matched, current) ->
    case resolve (maybe Unchecked (\found -> if found then Matched Set.empty else NoMatch) matched) day of
      desired | fmap modeName desired == current -> pure ()
      Just mode -> setDeclaration ledger source token mode
      Nothing -> SQL.execute conn "DELETE FROM declarations WHERE source = ? AND token = ?" (source, token)

declarations :: Ledger -> IO [(String, String, String)]
declarations (Ledger conn) = runBeamSqlite conn $ do
  rows <- runSelectReturningList $ select $ all_ (dbDeclarations schema)
  pure [(unpack s, unpack t, unpack mode) | Declaration s t mode <- rows]

setScanStatus :: Ledger -> String -> Status -> IO ()
setScanStatus (Ledger conn) source status =
  runBeamSqlite conn $
    runInsert $
      insertOnConflict
        (dbSources schema)
        (insertValues [Source (pack source) (Just (case status of Complete -> "complete"; Incomplete -> "incomplete"))])
        (conflictingFields sourceId)
        (onConflictUpdateInstead sourceStatus)

-- The final success and the finished marker persist together or not at all.
finishSource :: Ledger -> String -> IO ()
finishSource ledger@(Ledger conn) source = atomic ledger $ do
  setScanStatus ledger source Complete
  runBeamSqlite conn $
    runInsert $ insert (dbFinishedSources schema) (insertValues [Finished (pack source)])

finishedSources :: Ledger -> IO (Set.Set String)
finishedSources (Ledger conn) = runBeamSqlite conn $ do
  rows <- runSelectReturningList $ select $ all_ (dbFinishedSources schema)
  pure (Set.fromList [unpack source | Finished source <- rows])

scanStatuses :: Ledger -> IO [(String, Status)]
scanStatuses (Ledger conn) = runBeamSqlite conn $ do
  rows <- runSelectReturningList $ select $ all_ (dbSources schema)
  pure [(unpack s, if status == Just "complete" then Complete else Incomplete) | Source s status <- rows]
