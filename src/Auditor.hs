module Auditor (Command (..), SummaryVersion (..), options) where

import Options.Applicative

data SummaryVersion = V1 | V2 deriving (Eq, Show)

data Command = Scan | Export SummaryVersion deriving (Eq, Show)

options :: ParserInfo (Command, FilePath)
options = info (commands <**> helper) (fullDesc <> progDesc "Local programming language activity ledger")
  where
    commands =
      hsubparser
        ( subcommand "scan" (pure Scan) "Scan local Git branches and remote-tracking refs offline into SQLite. Skip merge diffs and retry unfinished commits."
            <> subcommand "export" (Export <$> version) "Export a private SQLite snapshot and sanitized JSON language summary offline"
        )
    subcommand name cmd description =
      command name (info ((,) <$> cmd <*> configFile <**> helper) (progDesc description))
    version =
      option
        (eitherReader parseVersion)
        ( long "summary-version" <> metavar "1|2" <> value V1
            <> help "JSON schema (default 1, use 2 for historical classifications and colors)"
        )
    parseVersion "1" = Right V1
    parseVersion "2" = Right V2
    parseVersion _ = Left "Expected summary version 1 or 2"
    configFile =
      strOption
        ( long "config" <> metavar "FILE" <> value "auditor.json"
            <> showDefault
            <> help "Read JSON configuration"
        )
