module Auditor.Scan (Detection(..), scan, scanWith) where

import Auditor.Changes (Change, extractChanges)
import Auditor.Config (Config, ledgerPath, sourcePaths)
import Auditor.History (enumerateSource)
import Auditor.Language (classifyChanges)
import qualified Data.Map.Strict as Map
import Auditor.Ledger
import Control.Exception (SomeAsyncException, SomeException, catchJust, fromException)
import Control.Monad (forM, when)
import Data.Int (Int64)
import qualified Database.SQLite.Simple as SQL

-- Nothing means unavailable or unfinished. Just [] is a complete result.
data Detection = Detection (Maybe [(String, Int64, Int64)]) (Maybe [(String, String)])

scan :: Config -> IO (Int, String)
scan config = scanWith config extractChanges detect
  where
    detect _ changes = case classifyChanges config changes of
      Left _ -> pure (Detection Nothing Nothing)
      Right rows -> pure (Detection (Just (counts rows)) Nothing)
    counts rows = [(lang,a,d) | (lang,(a,d)) <- Map.toList totals]
      where
        totals = Map.fromListWith add
          [(lang,(fromIntegral a,fromIntegral d)) | (Just lang,a,d,_,_) <- rows]
        add (a,d) (b,e) = (a+b,d+e)

scanWith :: Config -> (FilePath -> String -> IO (Either String [Change]))
         -> (String -> [Change] -> IO Detection) -> IO (Int, String)
scanWith config extract detect = catchJust synchronous run failure
  where
    run = withLedger (ledgerPath config) Scan $ \ledger -> do
      results <- forM (sourcePaths config) $ \(source, paths) -> isolate $ do
        -- An interruption must not leave an earlier success as current coverage.
        setScanStatus ledger source "incomplete"
        (pending, partial) <- enumerateSource config ledger source paths
        outcomes <- forM pending $ \(path, token, day) -> isolate $ do
          changes <- extract path token
          case changes of
            Left _ -> pure False
            Right inputs -> do
              result <- detect token inputs
              case result of
                Detection (Just counts) (Just evidence) -> do
                  recordCommit ledger (Activity source token day counts evidence)
                  pure True
                _ -> pure False
        let complete = not partial && and outcomes
        when complete (setScanStatus ledger source "complete")
        pure complete
      pure $ if and results then (0, "Scan complete") else
        (1, "Scan incomplete. Check repository paths, local history, detectors and ledger access, then retry.")

    failure err = pure $ case fromException err of
      Just sql | SQL.sqlError sql `elem` [SQL.ErrorBusy, SQL.ErrorLocked] ->
        (1, "Ledger busy. Retry after the active operation finishes.")
      _ -> (1, "Scan failed. Check ledger access and retry.")

isolate :: IO Bool -> IO Bool
isolate action = catchJust synchronous action (const (pure False))

synchronous :: SomeException -> Maybe SomeException
synchronous err = case fromException err :: Maybe SomeAsyncException of
  Just _ -> Nothing
  Nothing -> Just err
