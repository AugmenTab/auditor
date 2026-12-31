{-# LANGUAGE DeriveAnyClass, DeriveGeneric, FlexibleInstances #-}
{-# LANGUAGE MultiParamTypeClasses, OverloadedStrings, TypeFamilies #-}
module Auditor.Ledger.Schema where

import Control.Monad (unless)
import Data.Int (Int64)
import Data.Text (Text)
import Data.Time (Day)
import Database.Beam
import Database.Beam.Sqlite (Sqlite)
import qualified Database.SQLite.Simple as SQL

data SourceT f = Source
  { sourceId :: C f Text
  , sourceStatus :: C f (Maybe Text)
  } deriving (Generic, Beamable)

instance Table SourceT where
  data PrimaryKey SourceT f = SourceKey (C f Text) deriving (Generic, Beamable)
  primaryKey = SourceKey . sourceId

data CommitT f = Commit
  { commitSource :: C f Text
  , commitToken :: C f Text
  , commitDay :: C f Day
  } deriving (Generic, Beamable)

instance Table CommitT where
  data PrimaryKey CommitT f = CommitKey (C f Text) (C f Text) deriving (Generic, Beamable)
  primaryKey = CommitKey <$> commitSource <*> commitToken

data CountT f = Count
  { countSource :: C f Text
  , countToken :: C f Text
  , countLanguage :: C f Text
  , countAdditions :: C f Int64
  , countDeletions :: C f Int64
  } deriving (Generic, Beamable)

instance Table CountT where
  data PrimaryKey CountT f = CountKey (C f Text) (C f Text) (C f Text) deriving (Generic, Beamable)
  primaryKey = CountKey <$> countSource <*> countToken <*> countLanguage

data EvidenceT f = Evidence
  { evidenceSource :: C f Text
  , evidenceToken :: C f Text
  , evidenceTechnology :: C f Text
  , evidenceKind :: C f Text
  } deriving (Generic, Beamable)

instance Table EvidenceT where
  data PrimaryKey EvidenceT f = EvidenceKey (C f Text) (C f Text) (C f Text) (C f Text)
    deriving (Generic, Beamable)
  primaryKey = EvidenceKey <$> evidenceSource <*> evidenceToken <*> evidenceTechnology <*> evidenceKind

data DeclarationT f = Declaration
  { declarationSource :: C f Text
  , declarationToken :: C f Text
  , declarationMode :: C f Text
  } deriving (Generic, Beamable)

instance Table DeclarationT where
  data PrimaryKey DeclarationT f = DeclarationKey (C f Text) (C f Text) deriving (Generic, Beamable)
  primaryKey = DeclarationKey <$> declarationSource <*> declarationToken

data LedgerDb f = LedgerDb
  { dbSources :: f (TableEntity SourceT)
  , dbCommits :: f (TableEntity CommitT)
  , dbLanguageCounts :: f (TableEntity CountT)
  , dbTechnologyEvidence :: f (TableEntity EvidenceT)
  , dbDeclarations :: f (TableEntity DeclarationT)
  } deriving (Generic, Database Sqlite)

schema :: DatabaseSettings Sqlite LedgerDb
schema = defaultDbSettings

-- Called under the operation's initial exclusive transaction.
migrate :: SQL.Connection -> IO ()
migrate conn = do
  [SQL.Only version] <- SQL.query_ conn "PRAGMA user_version"
  case version :: Int of
    0 -> do
      [SQL.Only objects] <- SQL.query_ conn "SELECT count(*) FROM sqlite_master"
      if (objects :: Int) == 0 then mapM_ (SQL.execute_ conn) versionOne
        else fail "Unsupported ledger version 0 in nonempty database"
    1 -> checkTables conn versionOne
    _ -> fail ("Unsupported ledger version " ++ show version)

-- Match the table definitions shipped by Auditor. A user_version alone is
-- not a database identity. SQLite preserves these definitions in VACUUM INTO.
checkTables :: SQL.Connection -> [SQL.Query] -> IO ()
checkTables conn ddl = do
  tables <- SQL.query_ conn "SELECT sql FROM sqlite_master WHERE type='table'"
  let expected = [SQL.Only statement | SQL.Query statement <- init ddl]
  unless (all (`elem` tables) expected) (fail "Invalid Auditor schema")

validateExport :: SQL.Connection -> IO ()
validateExport conn = do
  [SQL.Only version] <- SQL.query_ conn "PRAGMA user_version"
  case version :: Int of
    1 -> checkTables conn versionOne
    _ -> fail "Unsupported ledger version"
  integrity <- SQL.query_ conn "PRAGMA integrity_check" :: IO [SQL.Only String]
  violations <- SQL.query_ conn "SELECT count(*) FROM pragma_foreign_key_check" :: IO [SQL.Only Int]
  unless (integrity == [SQL.Only "ok"] && violations == [SQL.Only 0]) (fail "Invalid ledger")

versionOne :: [SQL.Query]
versionOne =
  [ "CREATE TABLE sources (id TEXT NOT NULL PRIMARY KEY, status TEXT)"
  , "CREATE TABLE commits (source TEXT NOT NULL REFERENCES sources(id), token TEXT NOT NULL,\
    \ day TEXT NOT NULL, PRIMARY KEY(source,token))"
  , "CREATE TABLE language_counts (source TEXT NOT NULL, token TEXT NOT NULL, language TEXT NOT NULL,\
    \ additions INTEGER NOT NULL CHECK(additions >= 0), deletions INTEGER NOT NULL CHECK(deletions >= 0),\
    \ PRIMARY KEY(source,token,language), FOREIGN KEY(source,token) REFERENCES commits(source,token))"
  , "CREATE TABLE technology_evidence (source TEXT NOT NULL, token TEXT NOT NULL, technology TEXT NOT NULL,\
    \ kind TEXT NOT NULL CHECK(kind IN ('direct','file','project')), PRIMARY KEY(source,token,technology,kind),\
    \ FOREIGN KEY(source,token) REFERENCES commits(source,token))"
  , "CREATE TABLE declarations (source TEXT NOT NULL, token TEXT NOT NULL, mode TEXT NOT NULL,\
    \ PRIMARY KEY(source,token), FOREIGN KEY(source,token) REFERENCES commits(source,token))"
  , "PRAGMA user_version = 1"
  ]
