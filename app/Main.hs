module Main (main) where

import Auditor (checkBackends, options)
import Control.Monad (unless)
import Options.Applicative (execParser)
import System.Exit (die)

main :: IO ()
main = do
  cmd <- execParser options
  ready <- checkBackends
  unless ready (die "In-memory SQLite and JSON check failed")
  putStrLn (show cmd ++ " syntax accepted. Archive operations are not implemented.")
