module Main where

import Auditor.Config (loadConfig, ledgerPath)
import Auditor.Changes (extractChanges)
import Auditor.Ledger (withLedger, Operation(..))
import Auditor.Scan (scanWith, scan, Detection(..))
import Control.Exception (AsyncException(UserInterrupt), throwIO, try)
import Control.Monad (unless, when)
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
        n <- atomicModifyIORef' counter (\i -> (i+1,i+1))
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
        unless (not (null changes)) (fail "fixture changes missing")
        let missing part = mode == part && oid == target
            counts = if missing "language" then Nothing else Just [("Haskell",3,1)]
            evidence = if missing "technology" then Nothing else Just [("Orville","direct")]
        pure $ if missing "unknown" then Detection (Just []) (Just []) else Detection counts evidence
      report (code,msg) = do
        putStrLn msg
        hFlush stdout
        when (code /= 0) exitFailure
      run = scanWith cfg extract detect
  case mode of
    "production" -> scan cfg >>= report
    "initialize" -> withLedger (ledgerPath cfg) Scan (const (pure ()))
    "export" -> withLedger (ledgerPath cfg) Export (const (pure ()))
    "interrupt" -> do
      result <- try run :: IO (Either AsyncException (Int,String))
      case result of
        Left UserInterrupt -> pure ()
        _ -> fail "scan swallowed interruption"
    _ -> run >>= report
