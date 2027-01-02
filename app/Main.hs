module Main (main) where

import qualified Auditor as CLI
import Auditor.Config (Config, ledgerPath, loadConfig)
import Auditor.Ledger (Operation (Export), backup, withLedger)
import Auditor.Scan (finish, scan)
import Auditor.Summary (summaryJSON)
import Control.Exception (IOException, bracketOnError, catch, finally)
import qualified Data.ByteString.Lazy as Bytes
import qualified Database.SQLite.Simple as SQL
import Options.Applicative (execParser)
import System.Directory (canonicalizePath, doesDirectoryExist, doesPathExist, removeFile, renameFile)
import System.Exit (die)
import System.IO (hClose, openBinaryTempFile)

main :: IO ()
main = do
  (cmd, file) <- execParser CLI.options
  config <- loadConfig file >>= either die pure
  case cmd of
    CLI.Scan target -> do
      (code, report) <- maybe (scan config) (finish config) target
      if code == 0 then putStrLn report else die report
    CLI.Export version -> exportLedger version config >>= either die pure

exportLedger :: CLI.SummaryVersion -> Config -> IO (Either String ())
exportLedger version config = run `catch` databaseFailure `catch` outputFailure
  where
    snapshot = "snapshot.sqlite"
    summary = "summary.json"
    run = do
      source <- canonicalizePath (ledgerPath config)
      destinations <- mapM canonicalizePath [snapshot, summary]
      if source `elem` destinations
        then pure (Left "Export failed. Keep the ledger separate from both outputs.")
        else withLedger source Export writeArchive
    writeArchive ledger = do
      -- A previous snapshot may still be open or need recovery.
      sidecars <- mapM (doesPathExist . (snapshot ++)) ["-wal", "-shm", "-journal"]
      blockedDB <- doesDirectoryExist snapshot
      blockedJSON <- doesDirectoryExist summary
      if or sidecars || blockedDB
        then pure (Left "Export blocked. Use a directory clear of snapshot.sqlite and its sidecars.")
        else
          if blockedJSON
            then pure (Left "Export blocked. A directory occupies summary.json.")
            else do
              stage summary $ \json -> stage snapshot $ \db -> do
                backup ledger db
                summaryJSON version ledger >>= Bytes.writeFile json
              pure (Right ())
    databaseFailure err
      | SQL.sqlError err `elem` [SQL.ErrorBusy, SQL.ErrorLocked] =
        pure (Left "Ledger busy. Retry after the active operation finishes.")
      | otherwise = pure (Left "Export failed. Check the ledger and available snapshot space.")
    outputFailure :: IOException -> IO (Either String ())
    outputFailure _ = pure (Left "Export failed. Check the ledger, snapshot.sqlite and summary.json destinations, permissions and free space.")

-- Keep temporary files private and on the same filesystem as their destinations.
stage :: FilePath -> (FilePath -> IO ()) -> IO ()
stage name action =
  bracketOnError
    (openBinaryTempFile "." name)
    (\(path, handle) -> hClose handle `finally` removeFile path)
    (\(path, handle) -> hClose handle >> action path >> renameFile path name)
