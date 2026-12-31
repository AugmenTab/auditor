{-# LANGUAGE OverloadedStrings #-}
module Auditor.Ledger
  ( Ledger, Operation(..), Activity(..), withLedger, backup, atomic, recordCommit
  , completed, activities, setDeclaration, reconcileDeclarations, declarations, setScanStatus, scanStatuses
  ) where

import Auditor.Ledger.Schema
import Control.Exception (mask, onException)
import Control.Monad (forM_, unless)
import Data.Int (Int64)
import Data.List (sort)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Data.Text (pack, unpack)
import Data.Time (Day)
import System.Directory (getFileSize, makeAbsolute)
import Database.Beam
import Database.Beam.Backend.SQL.BeamExtensions
import Database.Beam.Sqlite (runBeamSqlite)
import qualified Database.SQLite.Simple as SQL

newtype Ledger = Ledger SQL.Connection
data Operation = Scan | Export
data Activity = Activity String String Day [(String, Int64, Int64)] [(String, String)]
  deriving (Eq, Show)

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
  -- SQLite URI mode prevents creation even if the path disappears after stat.
  let uri = "file:" ++ concatMap escape path ++ "?mode=rw"
  SQL.withConnection uri $ \conn -> do
    mode <- SQL.query_ conn "PRAGMA journal_mode" :: IO [SQL.Only String]
    case mode of
      -- Reserve the WAL writer while VACUUM runs outside a transaction.
      [SQL.Only "wal"] -> SQL.withExclusiveTransaction conn $ do
        validateExport conn
        SQL.withConnection uri (action . Ledger)
      _ -> do
        exclusive conn (validateExport conn)
        action (Ledger conn)
  where
    escape '%' = "%25"
    escape '?' = "%3f"
    escape '#' = "%23"
    escape c = [c]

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
completed (Ledger conn) source token = runBeamSqlite conn $ do
  rows <- runSelectReturningList $ select $ do
    row <- all_ (dbCommits schema)
    guard_ (commitSource row ==. val_ (pack source) &&. commitToken row ==. val_ (pack token))
    pure (commitToken row)
  pure (not (null rows))

recordCommit :: Ledger -> Activity -> IO ()
recordCommit ledger@(Ledger conn) (Activity source token day counts evidence) = atomic ledger $ do
  done <- completed ledger source token
  unless done $ runBeamSqlite conn $ do
    runInsert $ insertOnConflict (dbSources schema) (insertValues [Source s Nothing])
      anyConflict onConflictDoNothing
    runInsert $ insert (dbCommits schema) (insertValues [Commit s t day])
    runInsert $ insert (dbLanguageCounts schema) $ insertValues
      [Count s t (pack lang) plus minus | (lang,plus,minus) <- counts]
    runInsert $ insert (dbTechnologyEvidence schema) $ insertValues
      [Evidence s t (pack tech) (pack kind) | (tech,kind) <- Set.toList (Set.fromList evidence)]
  where
    s = pack source
    t = pack token

-- Group each child relation separately to avoid multiplying counts by the
-- number of observations or dropping commits with no classified activity.
activities :: Ledger -> IO [Activity]
activities (Ledger conn) = runBeamSqlite conn $ do
  commits <- runSelectReturningList $ select $ all_ (dbCommits schema)
  counts <- runSelectReturningList $ select $ all_ (dbLanguageCounts schema)
  evidence <- runSelectReturningList $ select $ all_ (dbTechnologyEvidence schema)
  let languages = Map.fromListWith (++)
        [((s,t), [(unpack lang,a,d)]) | Count s t lang a d <- counts]
      observations = Map.fromListWith (++)
        [((s,t), [(unpack tech,unpack kind)]) | Evidence s t tech kind <- evidence]
      rows key = sort . Map.findWithDefault [] key
  pure [Activity (unpack s) (unpack t) day (rows (s,t) languages) (rows (s,t) observations)
       | Commit s t day <- commits]

setDeclaration :: Ledger -> String -> String -> String -> IO ()
setDeclaration (Ledger conn) source token mode = runBeamSqlite conn $
  runInsert $ insertOnConflict (dbDeclarations schema)
    (insertValues [Declaration (pack source) (pack token) (pack mode)])
    (conflictingFields primaryKey) (onConflictUpdateInstead declarationMode)

reconcileDeclarations :: Ledger -> String -> (Day -> Maybe String) -> IO ()
reconcileDeclarations ledger@(Ledger conn) source resolve = atomic ledger $ do
  rows <- SQL.query conn
    "SELECT token, day, mode FROM commits LEFT JOIN declarations USING(source, token) WHERE source = ?"
    (SQL.Only source)
  forM_ rows $ \(token, day, current) ->
    case resolve day of
      desired | desired == current -> pure ()
      Just mode -> setDeclaration ledger source token mode
      Nothing -> SQL.execute conn "DELETE FROM declarations WHERE source = ? AND token = ?" (source, token)

declarations :: Ledger -> IO [(String,String,String)]
declarations (Ledger conn) = runBeamSqlite conn $ do
  rows <- runSelectReturningList $ select $ all_ (dbDeclarations schema)
  pure [(unpack s,unpack t,unpack mode) | Declaration s t mode <- rows]

setScanStatus :: Ledger -> String -> String -> IO ()
setScanStatus (Ledger conn) source status = runBeamSqlite conn $
  runInsert $ insertOnConflict (dbSources schema)
    (insertValues [Source (pack source) (Just (pack status))])
    (conflictingFields sourceId) (onConflictUpdateInstead sourceStatus)

scanStatuses :: Ledger -> IO [(String,String)]
scanStatuses (Ledger conn) = runBeamSqlite conn $ do
  rows <- runSelectReturningList $ select $ all_ (dbSources schema)
  pure [(unpack s, unpack status) | Source s (Just status) <- rows]
