{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import Auditor (Command(..), checkBackends, encodeSample, options, querySample)
import Control.Monad (unless)
import Data.Aeson (Value, decode)
import Options.Applicative (defaultPrefs, execParserPure, getParseResult)

check :: String -> Bool -> IO ()
check name passed = do
  unless passed (fail name)
  putStrLn (name ++ " passed")

main :: IO ()
main = do
  rows <- querySample
  check "beam-sqlite-smoke" (rows == [42])
  let expected = decode "{\"value\":17}" :: Maybe Value
  check "fleece-serialization-smoke" (expected /= Nothing && decode (encodeSample 17) == expected)
  check "backend round trip" =<< checkBackends
  let parse arg = getParseResult (execParserPure defaultPrefs options [arg])
  check "scan syntax" (parse "scan" == Just Scan)
  check "export syntax" (parse "export" == Just Export)
