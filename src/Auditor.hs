module Auditor (Command (..), SummaryVersion (..), options) where

import Options.Applicative

data SummaryVersion = V1 | V2 | V3 deriving (Eq, Show)

-- A scan covers every active source, or finishes one.
data Command = Scan (Maybe String) | Export SummaryVersion deriving (Eq, Show)

options :: ParserInfo (Command, FilePath)
options = info (commands <**> helper) (fullDesc <> progDesc "Local programming language activity ledger")
  where
    commands =
      hsubparser
        ( subcommand "scan" (Scan <$> final) "Scan one selected local branch per source offline into SQLite. Skip merge diffs, finished sources and recorded commits."
            <> subcommand "export" (Export <$> version) "Export a private SQLite snapshot and sanitized JSON language summary offline"
        )
    subcommand name cmd description =
      command name (info ((,) <$> cmd <*> configFile <**> helper) (progDesc description))
    final =
      optional $
        strOption
          ( long "finish" <> metavar "SOURCE_ID"
              <> help "Scan only this source, one last time. If that succeeds, later scans keep its records and never read its repository"
          )
    version =
      option
        (eitherReader parseVersion)
        ( long "summary-version" <> metavar "1|2|3" <> value V1
            <> help "JSON schema (default 1, use 2 for historical classifications and colors, 3 to add activity by AI service)"
        )
    parseVersion "1" = Right V1
    parseVersion "2" = Right V2
    parseVersion "3" = Right V3
    parseVersion _ = Left "Expected summary version 1, 2 or 3"
    configFile =
      strOption
        ( long "config" <> metavar "FILE" <> value "auditor.json"
            <> showDefault
            <> help "Read JSON configuration"
        )
