module Main (main) where

import Auditor (Command(..), checkBackends, options)
import Auditor.Scan (scan)
import Auditor.Config (loadConfig)
import Control.Monad (unless)
import Options.Applicative (execParser)
import System.Exit (die)

main :: IO ()
main = do
  (cmd, file) <- execParser options
  config <- loadConfig file >>= either die pure
  case cmd of
    Scan -> do
      (code, report) <- scan config
      if code == 0 then putStrLn report else die report
    Export -> do
      ready <- checkBackends
      unless ready (die "In-memory SQLite and JSON check failed")
      putStrLn "Export configuration accepted. Export is not implemented."
