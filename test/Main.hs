{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import Auditor (Command(..), checkBackends, encodeSample, options, querySample)
import Auditor.Config
import Control.Exception (bracket)
import Control.Monad (unless)
import Data.Aeson (Value, decode)
import Data.List (isInfixOf)
import Data.Time (fromGregorian)
import System.Directory (getCurrentDirectory, getTemporaryDirectory, removeFile, withCurrentDirectory)
import System.FilePath ((</>))
import System.IO (hClose, openTempFile)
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
  check "scan syntax" (parse "scan" == Just (Scan, "auditor.json"))
  check "export syntax" (parse "export" == Just (Export, "auditor.json"))
  let args = ["export", "--config", "other.json"]
  check "config override" (getParseResult (execParserPure defaultPrefs options args)
                            == Just (Export, "other.json"))
  root <- getCurrentDirectory
  sample <- load "examples/auditor.json"
  again <- withCurrentDirectory "examples" (load "auditor.json")
  let paths = map ((root </> "examples/repos") </>) ["main", "copy"]
  check "sample paths" (all (\c -> sourcePaths c == [("demo", paths)] &&
    ledgerPath c == root </> "examples/data/ledger.sqlite") [sample, again])
  check "exact identities" (authorNames sample == ["Casey Example"] &&
    authorEmails sample == ["casey@example.test"] && coAuthors sample)
  check "component exclusions" (excluded sample "src/vendor/a" && not (excluded sample "vendorized/a"))
  check "language precedence" (languageOverride sample "src/example.m" == Just "Mercury" &&
    languageOverride sample "other/example.m" == Nothing)
  let mode = modeOn sample "demo"
  check "inclusive range" (mode (fromGregorian 2024 2 28) == Just AIAssisted &&
    mode (fromGregorian 2024 3 1) == Just AIAssisted && mode (fromGregorian 2024 3 2) == Just Independent)
  tmp <- getTemporaryDirectory
  bracket (openTempFile tmp "settings.json") (removeFile . fst) $ \(file, handle) -> do
    hClose handle
    let fixture extra = writeFile file $ "{\"ledger\":\"unused\",\"names\":[\"Private\"]," ++
          "\"exclusions\":[],\"sources\":[{\"id\":\"a\",\"paths\":[\"clone\"]}" ++ extra ++ "]}"
    fixture ""
    c <- load file
    check "optional settings" (not (excluded c "vendor/x" || coAuthors c) &&
      modeOn c "a" (fromGregorian 2024 1 1) == Nothing)
    fixture ",{\"id\":\"b\",\"paths\":[\"other/../clone\"]}"
    result <- loadConfig file
    check "private path conflict diagnostic" $ case result of
      Left err -> "ambiguous" `isInfixOf` err && not ("Private" `isInfixOf` err)
      Right _ -> False
  where
    load file = loadConfig file >>= either fail pure
