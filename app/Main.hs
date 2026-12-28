module Main (main) where

import Auditor (checkBackends, options)
import Auditor.Config (loadConfig)
import Control.Monad (unless)
import Options.Applicative (execParser)
import System.Exit (die)

main :: IO ()
main = do
  (cmd, file) <- execParser options
  _ <- loadConfig file >>= either die pure
  ready <- checkBackends
  unless ready (die "In-memory SQLite and JSON check failed")
  putStrLn (show cmd ++ " configuration accepted. Archive operations are not implemented.")
