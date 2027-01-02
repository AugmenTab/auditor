{-# LANGUAGE DeriveAnyClass #-}
{-# LANGUAGE DeriveGeneric #-}
{-# LANGUAGE FlexibleInstances #-}
{-# LANGUAGE MultiParamTypeClasses #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TypeFamilies #-}

module Auditor.Ledger.Schema where

import Control.Monad (unless)
import Data.Int (Int64)
import Data.Text (Text)
import qualified Data.Text as Text
import Data.Time (Day)
import Database.Beam
import Database.Beam.Sqlite (Sqlite)
import qualified Database.SQLite.Simple as SQL

data SourceT f = Source
  { sourceId :: C f Text,
    sourceStatus :: C f (Maybe Text)
  }
  deriving (Generic, Beamable)

instance Table SourceT where
  data PrimaryKey SourceT f = SourceKey (C f Text) deriving (Generic, Beamable)
  primaryKey = SourceKey . sourceId

data CommitT f = Commit
  { commitSource :: C f Text,
    commitToken :: C f Text,
    commitDay :: C f Day
  }
  deriving (Generic, Beamable)

instance Table CommitT where
  data PrimaryKey CommitT f = CommitKey (C f Text) (C f Text) deriving (Generic, Beamable)
  primaryKey = CommitKey <$> commitSource <*> commitToken

data CountT f = Count
  { countSource :: C f Text,
    countToken :: C f Text,
    countLanguage :: C f Text,
    countAdditions :: C f Int64,
    countDeletions :: C f Int64
  }
  deriving (Generic, Beamable)

instance Table CountT where
  data PrimaryKey CountT f = CountKey (C f Text) (C f Text) (C f Text) deriving (Generic, Beamable)
  primaryKey = CountKey <$> countSource <*> countToken <*> countLanguage

data EvidenceT f = Evidence
  { evidenceSource :: C f Text,
    evidenceToken :: C f Text,
    evidenceTechnology :: C f Text,
    evidenceKind :: C f Text
  }
  deriving (Generic, Beamable)

instance Table EvidenceT where
  data PrimaryKey EvidenceT f = EvidenceKey (C f Text) (C f Text) (C f Text) (C f Text)
    deriving (Generic, Beamable)
  primaryKey = EvidenceKey <$> evidenceSource <*> evidenceToken <*> evidenceTechnology <*> evidenceKind

data DeclarationT f = Declaration
  { declarationSource :: C f Text,
    declarationToken :: C f Text,
    declarationMode :: C f Text
  }
  deriving (Generic, Beamable)

instance Table DeclarationT where
  data PrimaryKey DeclarationT f = DeclarationKey (C f Text) (C f Text) deriving (Generic, Beamable)
  primaryKey = DeclarationKey <$> declarationSource <*> declarationToken

data RunT f = Run
  { runSource :: C f Text,
    runToken :: C f Text,
    runRule :: C f Text
  }
  deriving (Generic, Beamable)

instance Table RunT where
  data PrimaryKey RunT f = RunKey (C f Text) (C f Text) deriving (Generic, Beamable)
  primaryKey = RunKey <$> runSource <*> runToken

data ClassificationT f = Classification
  { classificationSource :: C f Text,
    classificationToken :: C f Text,
    classificationLanguage :: C f Text,
    classificationMethod :: C f Text,
    classificationAdditions :: C f Int64,
    classificationDeletions :: C f Int64
  }
  deriving (Generic, Beamable)

instance Table ClassificationT where
  data PrimaryKey ClassificationT f = ClassificationKey (C f Text) (C f Text) (C f Text) (C f Text)
    deriving (Generic, Beamable)
  primaryKey =
    ClassificationKey <$> classificationSource <*> classificationToken
      <*> classificationLanguage
      <*> classificationMethod

data CheckT f = Check
  { checkSource :: C f Text,
    checkToken :: C f Text,
    checkMatched :: C f Bool
  }
  deriving (Generic, Beamable)

instance Table CheckT where
  data PrimaryKey CheckT f = CheckKey (C f Text) (C f Text) deriving (Generic, Beamable)
  primaryKey = CheckKey <$> checkSource <*> checkToken

-- Empty strings mean unknown. SQLite treats nulls in a key as distinct, which
-- would let an incomplete credit repeat.
data CreditT f = Credit
  { creditSource :: C f Text,
    creditToken :: C f Text,
    creditService :: C f Text,
    creditModel :: C f Text,
    creditVersion :: C f Text
  }
  deriving (Generic, Beamable)

instance Table CreditT where
  data PrimaryKey CreditT f = CreditKey (C f Text) (C f Text) (C f Text) (C f Text) (C f Text)
    deriving (Generic, Beamable)
  primaryKey =
    CreditKey <$> creditSource <*> creditToken <*> creditService <*> creditModel <*> creditVersion

newtype FinishedT f = Finished {finishedSource :: C f Text}
  deriving (Generic, Beamable)

instance Table FinishedT where
  data PrimaryKey FinishedT f = FinishedKey (C f Text) deriving (Generic, Beamable)
  primaryKey = FinishedKey . finishedSource

data LedgerDb f = LedgerDb
  { dbSources :: f (TableEntity SourceT),
    dbCommits :: f (TableEntity CommitT),
    dbLanguageCounts :: f (TableEntity CountT),
    dbTechnologyEvidence :: f (TableEntity EvidenceT),
    dbClassificationRuns :: f (TableEntity RunT),
    dbClassifications :: f (TableEntity ClassificationT),
    dbCoAuthorChecks :: f (TableEntity CheckT),
    dbServiceCredits :: f (TableEntity CreditT),
    dbDeclarations :: f (TableEntity DeclarationT),
    dbFinishedSources :: f (TableEntity FinishedT)
  }
  deriving (Generic, Database Sqlite)

schema :: DatabaseSettings Sqlite LedgerDb
schema = defaultDbSettings

-- Each version extends the previous one.
versions :: [[SQL.Query]]
versions = [versionOne, versionTwo, versionThree, versionFour, versionFive]

-- Called under the operation's initial exclusive transaction.
migrate :: SQL.Connection -> IO ()
migrate conn = do
  [SQL.Only version] <- SQL.query_ conn "PRAGMA user_version"
  if version == 0
    then do
      [SQL.Only objects] <- SQL.query_ conn "SELECT count(*) FROM sqlite_master"
      unless ((objects :: Int) == 0) (fail "Unsupported ledger version 0 in nonempty database")
    else checkVersion conn
  mapM_ (SQL.execute_ conn) (concat (drop version versions))

-- Match the table definitions shipped by Auditor. A user_version alone is
-- not a database identity. SQLite preserves these definitions in VACUUM INTO.
checkTables :: SQL.Connection -> [SQL.Query] -> IO ()
checkTables conn ddl = do
  tables <- SQL.query_ conn "SELECT sql FROM sqlite_master WHERE type='table'"
  let expected = [SQL.Only statement | SQL.Query statement <- ddl, "CREATE TABLE" `Text.isPrefixOf` statement]
  unless (all (`elem` tables) expected) (fail "Invalid Auditor schema")

-- A stale version marker must never hide retained evidence or start a second
-- migration over a partial schema.
checkAbsent :: SQL.Connection -> [SQL.Query] -> IO ()
checkAbsent conn ddl = do
  tables <- SQL.query_ conn "SELECT lower(name) FROM sqlite_master WHERE type='table'"
  let later = [name | SQL.Query statement <- ddl, "CREATE" : "TABLE" : name : _ <- [Text.words statement]]
  unless (all (`notElem` map SQL.fromOnly tables) later) (fail "Contradictory ledger version")

checkVersion :: SQL.Connection -> IO ()
checkVersion conn = do
  [SQL.Only version] <- SQL.query_ conn "PRAGMA user_version"
  unless (version >= 1 && version <= length versions) (fail ("Unsupported ledger version " ++ show version))
  let (present, later) = splitAt version versions
  checkTables conn (concat present)
  checkAbsent conn (concat later)

validateExport :: SQL.Connection -> IO ()
validateExport conn = do
  checkVersion conn
  integrity <- SQL.query_ conn "PRAGMA integrity_check" :: IO [SQL.Only String]
  violations <- SQL.query_ conn "SELECT count(*) FROM pragma_foreign_key_check" :: IO [SQL.Only Int]
  unless (integrity == [SQL.Only "ok"] && violations == [SQL.Only 0]) (fail "Invalid ledger")

versionOne :: [SQL.Query]
versionOne =
  [ "CREATE TABLE sources (id TEXT NOT NULL PRIMARY KEY, status TEXT)",
    "CREATE TABLE commits (source TEXT NOT NULL REFERENCES sources(id), token TEXT NOT NULL,\
    \ day TEXT NOT NULL, PRIMARY KEY(source,token))",
    "CREATE TABLE language_counts (source TEXT NOT NULL, token TEXT NOT NULL, language TEXT NOT NULL,\
    \ additions INTEGER NOT NULL CHECK(additions >= 0), deletions INTEGER NOT NULL CHECK(deletions >= 0),\
    \ PRIMARY KEY(source,token,language), FOREIGN KEY(source,token) REFERENCES commits(source,token))",
    "CREATE TABLE technology_evidence (source TEXT NOT NULL, token TEXT NOT NULL, technology TEXT NOT NULL,\
    \ kind TEXT NOT NULL CHECK(kind IN ('direct','file','project')), PRIMARY KEY(source,token,technology,kind),\
    \ FOREIGN KEY(source,token) REFERENCES commits(source,token))",
    "CREATE TABLE declarations (source TEXT NOT NULL, token TEXT NOT NULL, mode TEXT NOT NULL,\
    \ PRIMARY KEY(source,token), FOREIGN KEY(source,token) REFERENCES commits(source,token))",
    "PRAGMA user_version = 1"
  ]

-- Missing run rows mean legacy commits with unknown evidence. A new commit
-- gets a run even when every side was binary, excluded or unchanged.
versionTwo :: [SQL.Query]
versionTwo =
  [ "CREATE TABLE classification_runs (source TEXT NOT NULL, token TEXT NOT NULL, rule TEXT NOT NULL,\
    \ PRIMARY KEY(source,token), FOREIGN KEY(source,token) REFERENCES commits(source,token)) WITHOUT ROWID",
    "CREATE TABLE classifications (source TEXT NOT NULL, token TEXT NOT NULL, language TEXT NOT NULL,\
    \ method TEXT NOT NULL CHECK(method IN ('filename','extension','shebang','modeline','syntax','override','unclassified')),\
    \ additions INTEGER NOT NULL CHECK(additions >= 0), deletions INTEGER NOT NULL CHECK(deletions >= 0),\
    \ CHECK((language='')=(method='unclassified')), PRIMARY KEY(source,token,language,method),\
    \ FOREIGN KEY(source,token) REFERENCES classification_runs(source,token)) WITHOUT ROWID",
    "PRAGMA user_version = 2"
  ]

-- Trailer inspection results, kept apart from the effective mode. A missing
-- row means the commit was never checked, including all migrated commits.
versionThree :: [SQL.Query]
versionThree =
  [ "CREATE TABLE co_author_checks (source TEXT NOT NULL, token TEXT NOT NULL,\
    \ matched INTEGER NOT NULL CHECK(matched IN (0,1)), PRIMARY KEY(source,token),\
    \ FOREIGN KEY(source,token) REFERENCES commits(source,token)) WITHOUT ROWID",
    "PRAGMA user_version = 3"
  ]

-- Recognized service, model and version labels for positive checks. A check
-- without credits matched an identity that has no known service.
versionFour :: [SQL.Query]
versionFour =
  [ "CREATE TABLE service_credits (source TEXT NOT NULL, token TEXT NOT NULL,\
    \ service TEXT NOT NULL CHECK(service<>''), model TEXT NOT NULL, version TEXT NOT NULL,\
    \ CHECK(version='' OR model<>''), PRIMARY KEY(source,token,service,model,version),\
    \ FOREIGN KEY(source,token) REFERENCES co_author_checks(source,token)) WITHOUT ROWID",
    "PRAGMA user_version = 4"
  ]

-- Sources whose final scan succeeded. Only an explicit request adds a row, so
-- migrated sources stay active whatever their last status was.
versionFive :: [SQL.Query]
versionFive =
  [ "CREATE TABLE finished_sources (source TEXT NOT NULL PRIMARY KEY REFERENCES sources(id)) WITHOUT ROWID",
    "PRAGMA user_version = 5"
  ]
