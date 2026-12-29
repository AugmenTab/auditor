{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import Auditor (Command(..), checkBackends, encodeSample, options, querySample)
import Auditor.Config
import Auditor.History (enumerateHistory)
import System.Process (readProcess)
import qualified Auditor.Ledger as Ledger
import qualified Database.SQLite.Simple as SQL
import Control.Exception (bracket, try)
import Control.Monad (unless)
import Data.Aeson (Value, decode)
import Data.List (isInfixOf, sort)
import Data.Time (fromGregorian)
import System.Directory (getCurrentDirectory, getTemporaryDirectory, removeDirectoryRecursive, removeFile, withCurrentDirectory)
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
  checkLedger tmp
  checkHistory tmp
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

checkLedger :: FilePath -> IO ()
checkLedger tmp = bracket (openTempFile tmp "ledger.sqlite") (removeFile . fst) $ \(file, handle) -> do
  hClose handle
  let activity = Ledger.Activity "demo" "abc" (fromGregorian 2024 3 1) [("Haskell",2,1)]
      hit = ("WAI","direct")
  Ledger.withLedger file Ledger.Scan $ \db -> do
    Ledger.setScanStatus db "demo" "incomplete"
    failed <- try (Ledger.recordCommit db (activity [("WAI","invalid")])) :: IO (Either SQL.SQLError ())
    check "reject invalid evidence" (either ((== SQL.ErrorConstraint) . SQL.sqlError) (const False) failed)
    check "failed standalone write rolled back" . not =<< Ledger.completed db "demo" "abc"
    Ledger.recordCommit db (activity [hit,hit])
    Ledger.setDeclaration db "demo" "abc" "ai-assisted"
    Ledger.setDeclaration db "demo" "abc" "independent"
    Ledger.setScanStatus db "demo" "complete"
  Ledger.withLedger file Ledger.Export $ \db -> do
    check "retry and collapse repeated hits" . (== [activity [hit]]) =<< Ledger.activities db
    check "update declaration" . (== [("demo","abc","independent")]) =<< Ledger.declarations db
    check "update scan status" . (== [("demo","complete")]) =<< Ledger.scanStatuses db

checkHistory :: FilePath -> IO ()
checkHistory tmp = bracket (head . lines <$> readProcess "mktemp" ["-d",tmp </> "history.XXXXXXXX"] "")
  removeDirectoryRecursive $ \dir -> withCurrentDirectory dir $ do
    [root, direct, trailer] <- lines <$> readProcess "bash" ["-eu", "-c", fixture] ""
    Ledger.withLedger "ledger.sqlite" Ledger.Scan $ \db -> do
      let run identities enabled = do
            writeFile "history.json" $ "{\"ledger\":\"ledger.sqlite\"," ++ identities ++ "," ++
              "\"sources\":[{\"id\":\"repo\",\"paths\":[\"clone\"]}],\"coAuthors\":" ++ enabled ++ "}"
            config <- loadConfig "history.json" >>= either fail pure
            (rows, missing) <- enumerateHistory config db
            pure (sort [token | (_,token,_) <- rows], missing)
          emails = "\"emails\":[\"me@example.org\"]"
      check "ignore graft and malformed messages for direct authors" . (== (sort [root,direct], [])) =<< run emails "false"
      check "retain valid trailers and retry unreadable messages" . (== (sort [root,direct,trailer], ["repo"])) =<< run emails "true"
      check "name-only trailers require valid addresses" . (== ([trailer], ["repo"])) =<<
        run "\"names\":[\"Me\"]" "true"
  where
    -- hash-object preserves invalid bytes that commit-tree might re-encode.
    fixture = unlines
      [ "git init -q clone && cd clone"
      , "git config trailer.separators ="
      , "tree=$(git mktree </dev/null)"
      , "commit() {"
      , "  { echo tree $tree; if [[ -n $1 ]]; then echo parent $1; fi; if [[ -n ${4:-} ]]; then echo parent $4; fi"
      , "    echo \"author Author <$2@example.org> 1700000000 +0000\""
      , "    echo 'committer Builder <b@example.org> 1700000000 +0000'"
      , "    printf '\\n%b\\n' \"$3\"; } | git hash-object -w -t commit --stdin"
      , "}"
      , "root=$(commit '' me root)"
      , "direct=$(commit $root me '\\xff')"
      , "other=$(commit $root other '\\xff')"
      , "bad=$(commit $other other 'subject\\n\\nCo-authored-by: Me <me@.>')"
      , "bad=$(commit $bad other 'subject\\n\\nCo-authored-by: Me <me@bad..example>')"
      , "tip=$(commit $bad other 'subject\\n\\nReviewed-by : Someone\\n <someone@example.org>\\nCo-authored-by: Me <me@example.org>' $direct)"
      , "git update-ref refs/heads/test $tip"
      , "echo $tip >.git/info/grafts"
      , "printf '%s\\n' $root $direct $tip"
      ]
