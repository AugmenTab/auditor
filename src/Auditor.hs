{-# LANGUAGE OverloadedStrings #-}
module Auditor (Command(..), options, querySample, encodeSample, checkBackends) where

import Data.ByteString.Lazy (ByteString)
import Data.Int (Int32)
import Database.Beam (QExpr, runSelectReturningList, select, val_)
import Database.Beam.Sqlite (Sqlite, runBeamSqlite)
import Database.SQLite.Simple (withConnection)
import qualified Fleece.Aeson as Aeson
import qualified Fleece.Core as Fleece
import Options.Applicative

data Command = Scan | Export deriving (Eq, Show)

options :: ParserInfo (Command, FilePath)
options = info (commands <**> helper) (fullDesc <> progDesc "Local programming language activity ledger")
  where
    commands = hsubparser
      ( subcommand "scan" Scan "Scan local Git branches and remote-tracking refs offline into SQLite. Skip merge diffs and retry unfinished commits."
     <> subcommand "export" Export "Export a private SQLite snapshot and sanitized JSON language summary offline" )
    subcommand name cmd description =
      command name (info ((,) cmd <$> configFile <**> helper) (progDesc description))
    configFile = strOption (long "config" <> metavar "FILE" <> value "auditor.json"
                         <> showDefault <> help "Read JSON configuration")

-- Exercise the backend without creating an archive or touching user data.
querySample :: IO [Int32]
querySample = withConnection ":memory:" $ \conn ->
  runBeamSqlite conn $ runSelectReturningList $ select $
    pure (val_ 20 + val_ 22 :: QExpr Sqlite s Int32)

newtype Sample = Sample { sampleValue :: Int } deriving Eq

sampleSchema :: Fleece.Fleece t => Fleece.Schema t Sample
sampleSchema = Fleece.objectNamed "Sample" $
  Fleece.constructor Sample Fleece.#+ Fleece.required "value" sampleValue Fleece.int

encodeSample :: Int -> ByteString
encodeSample = Aeson.encode sampleSchema . Sample

checkBackends :: IO Bool
checkBackends = do
  rows <- querySample
  pure $ case rows of
    [result] -> Aeson.decode sampleSchema (encodeSample (fromIntegral result)) == Right (Sample 42)
    _ -> False
