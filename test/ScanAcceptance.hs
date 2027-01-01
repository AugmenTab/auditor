module ScanAcceptance (main) where

import Auditor.Changes (extractChanges)
import Auditor.Config (ledgerPath, loadConfig)
import Auditor.Language (Method (..), Observation (..))
import Auditor.Ledger (Operation (..), withLedger)
import Auditor.Scan (Detection (..), scan, scanWith)
import Control.Exception (AsyncException (UserInterrupt), throwIO, try)
import Control.Monad (when)
import Data.IORef
import System.Environment (getArgs)
import System.Exit (exitFailure)
import System.IO (hFlush, stdout)

main :: IO ()
main = do
  [mode, target] <- getArgs
  cfg <- loadConfig "config.json" >>= either fail pure
  counter <- newIORef (0 :: Int)
  let extract path oid = do
        n <- atomicModifyIORef' counter (\i -> (i + 1, i + 1))
        when (mode == "interrupt" && n == 2) (throwIO UserInterrupt)
        appendFile "calls" (oid ++ "\n")
        when (mode == "hold" && n == 1) $ do
          writeFile "ready" "ready"
          _ <- getLine
          pure ()
        if mode == "error" && oid == target
          then pure (Left (concat (replicate 10000 "PRIVATE-ERROR")))
          else extractChanges path oid
      detect oid changes = do
        when (null changes) (fail "fixture changes missing")
        let missing part = mode == part && oid == target
        pure $
          if missing "language"
            then Failed
            else
              Detected
                "fixture"
                [Observation (Just "Haskell") 3 1 Extension | not (missing "unknown")]
      report (code, msg) = do
        putStrLn msg
        hFlush stdout
        when (code /= 0) exitFailure
      run = scanWith cfg extract detect
  case mode of
    "production" -> scan cfg >>= report
    "initialize" -> withLedger (ledgerPath cfg) Scan (const (pure ()))
    "export" -> withLedger (ledgerPath cfg) Export (const (pure ()))
    "interrupt" -> do
      result <- try run :: IO (Either AsyncException (Int, String))
      case result of
        Left UserInterrupt -> pure ()
        _ -> fail "scan swallowed interruption"
    _ -> run >>= report
