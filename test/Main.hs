{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Auditor (Command (..), SummaryVersion (..), options)
import Auditor.Changes (Change (..), FileMode (..), Side (..), extractChanges)
import Auditor.Config
import Auditor.History (enumerateHistory)
import Auditor.Language (Method (..), Observation (..), classifyChanges, ruleVersion)
import qualified Auditor.Ledger as Ledger
import Auditor.Metrics (activeDays, additions, deletions, fullLedgerMetrics, overall)
import qualified ChangesAcceptance
import qualified ConfigAcceptance
import Control.Exception (bracket, try)
import Control.Monad (unless)
import Data.Aeson (Value, decode)
import qualified Data.ByteString.Char8 as B
import Data.ByteString.Lazy (ByteString)
import Data.Int (Int32)
import Data.List (isInfixOf, sort)
import qualified Data.Map.Strict as Map
import Data.Maybe (isJust, isNothing)
import Data.Time (fromGregorian)
import Database.Beam (QExpr, runSelectReturningList, select, val_)
import Database.Beam.Sqlite (Sqlite, runBeamSqlite)
import Database.SQLite.Simple (withConnection)
import qualified Database.SQLite.Simple as SQL
import qualified ExportOwner
import qualified Fleece.Aeson as Aeson
import qualified Fleece.Core as Fleece
import qualified HistoryAcceptance
import qualified LanguageAcceptance
import qualified LedgerAcceptance
import qualified MetricsAcceptance
import Options.Applicative (defaultPrefs, execParserPure, getParseResult)
import qualified ScanAcceptance
import qualified SummaryAcceptance
import System.Directory (doesFileExist, getCurrentDirectory, getTemporaryDirectory, removeDirectoryRecursive, removeFile, renameFile, withCurrentDirectory)
import System.Environment (getArgs, withArgs)
import System.FilePath ((</>))
import System.IO (hClose, openTempFile)
import System.Process (readProcess)

check :: String -> Bool -> IO ()
check name passed = do
  unless passed (fail name)
  putStrLn (name ++ " passed")

main :: IO ()
main = do
  args <- getArgs
  case args of
    [] -> smoke
    name : rest -> case lookup name fixtures of
      Just run -> withArgs rest run
      Nothing -> fail "Unknown acceptance fixture"
  where
    fixtures =
      [("changes", ChangesAcceptance.main), ("config", ConfigAcceptance.main), ("exportowner", ExportOwner.main), ("history", HistoryAcceptance.main), ("language", LanguageAcceptance.main), ("ledger", LedgerAcceptance.main), ("metrics", MetricsAcceptance.main), ("scan", ScanAcceptance.main), ("summary", SummaryAcceptance.main)]

smoke :: IO ()
smoke = do
  rows <- querySample
  check "beam-sqlite-smoke" (rows == [42])
  let expected = decode "{\"value\":17}" :: Maybe Value
  check "fleece-serialization-smoke" (isJust expected && decode (encodeSample 17) == expected)
  check "backend round trip" =<< checkBackends
  let parse arg = getParseResult (execParserPure defaultPrefs options [arg])
  check "scan syntax" (parse "scan" == Just (Scan Nothing, "auditor.json"))
  check "finish syntax" (getParseResult (execParserPure defaultPrefs options ["scan", "--finish", "old job"]) == Just (Scan (Just "old job"), "auditor.json"))
  check "export syntax" (parse "export" == Just (Export V1, "auditor.json"))
  let args = ["export", "--config", "other.json"]
  check
    "config override"
    ( getParseResult (execParserPure defaultPrefs options args)
        == Just (Export V1, "other.json")
    )
  -- Container builds can mount the examples separately from the build tree.
  local <- doesFileExist "examples/auditor.json"
  root <- if local then getCurrentDirectory else pure "/work"
  sample <- load (root </> "examples/auditor.json")
  again <- withCurrentDirectory (root </> "examples") (load "auditor.json")
  let paths = map ((root </> "examples/repos") </>) ["main", "copy"]
  check
    "sample paths"
    ( all
        ( \c ->
            sourcePaths c == [("demo", paths)]
              && ledgerPath c == root </> "examples/data/ledger.sqlite"
        )
        [sample, again]
    )
  check
    "exact identities"
    ( authorNames sample == ["Casey Example"]
        && authorEmails sample == ["casey@example.test", "casey.example.test"]
        && coAuthors sample
    )
  check "component exclusions" (excluded sample "src/vendor/a" && not (excluded sample "vendorized/a"))
  check
    "language precedence"
    ( languageOverride sample "src/example.m" == Just "Mercury"
        && isNothing (languageOverride sample "other/example.m")
    )
  let mercury = ":-\tmodule sample.\n:- interface.\n"
      objc = "@interface\tSample : NSObject\n@end\n"
      comment body = "/*\n" <> body <> "*/\n"
      language label path body lang origin = do
        let ls = B.lines body
            change = TextChange Nothing (Just (Side path Regular body (length ls)))
        check label (classifyChanges sample [change] == Right [Observation lang (fromIntegral (length ls)) 0 origin])
      syntaxCase label body lang = language label "sample.m" body (Just lang) Syntax
      unresolved label body = language label "sample.m" body Nothing Unclassified
  unresolved "comment alone" (comment objc)
  unresolved "MATLAB block comment" ("%{\n" <> objc <> "%}\n")
  unresolved "incidental ex suffix" "index: ft=python"
  unresolved "conflicting modelines" "/* -*- python -*- -*- ruby -*- */"
  unresolved "ambiguous extension" "value = 1;"
  language "modeline and syntax disagree" "sample.m" ("/* vim: ft=objc */\n" <> mercury) Nothing Unclassified
  language "override ignores active syntax" "src/example.m" objc (Just "Mercury") Override
  syntaxCase "active Mercury" mercury "Mercury"
  syntaxCase "active Objective-C" objc "Objective-C"
  syntaxCase "commented Objective-C" (mercury <> comment objc) "Mercury"
  syntaxCase "commented Mercury" (comment mercury <> objc) "Objective-C"
  unresolved "conflicting tab-separated declarations" (mercury <> objc)
  unresolved "inline block comment" "/* @interface Test */ value = 1;"
  unresolved "line comments" "// @interface Test\n% :- module test."
  unresolved "quoted delimiter" "s = \"/*\"; /*\n@interface Test\n*/"
  let node = "#!/usr/bin/env node\n"
  language "ambiguous interpreter" "tool" node Nothing Unclassified
  language "interpreter excludes modeline" "tool" (node <> "# -*- mode: python -*-\n") Nothing Unclassified
  language "modeline narrows interpreter" "tool" (node <> "// vim: ft=typescript\n") (Just "TypeScript") Modeline
  language "commented modeline" "tool" "/* -*- mode: python -*- */" (Just "Python") Modeline
  language "commented Rust" "sample.rs" (comment "fn foo() {}\n") Nothing Unclassified
  language "Rust item" "sample.rs" "pub struct A;\n" (Just "Rust") Syntax
  language "modeline beats content" "sample.h" "// vim: ft=cpp\n@interface A\n" (Just "C++") Modeline
  let usual path lang = language ("usual " ++ lang) path "plain\n" (Just lang) Extension
      content path body lang = language ("content " ++ lang ++ " " ++ B.unpack path) path body (Just lang) Syntax
      neither path body = language ("unresolved " ++ B.unpack path) path body Nothing Unclassified
  usual "a.ts" "TypeScript"
  usual "a.tsx" "TSX"
  usual "a.html" "HTML"
  usual "a.json" "JSON"
  usual "a.md" "Markdown"
  usual "a.txt" "Text"
  usual "a.yaml" "YAML"
  usual "a.yml" "YAML"
  usual "a.sql" "SQL"
  usual "a.h" "C"
  language "empty-looking Markdown" "a.md" "\n" (Just "Markdown") Extension
  language "generic is not a tag" "a.ts" "f<TSomething>()\n" (Just "TypeScript") Extension
  language "Markdown mentioning a definition" "a.md" "Text\n(define_insn\n" (Just "Markdown") Extension
  language "unversioned API key" "a.json" "{\"openapi\": true}\n" (Just "JSON") Extension
  language "unquoted API version" "a.json" "{\"openapi\": 300}\n" (Just "JSON") Extension
  language "unfinished API version" "a.json" "{\"openapi\":\"3.0-preview\"}\n" (Just "JSON") Extension
  language "unquoted Swagger version" "a.json" "{\"swagger\": 200}\n" (Just "JSON") Extension
  language "unfinished Swagger version" "a.json" "{\"swagger\":\"2.0-preview\"}\n" (Just "JSON") Extension
  language "joined XML declaration" "a.tsx" "<?xmlversion=\"1.0\"?>\n" (Just "TSX") Extension
  language "bracketed settings" "a.txt" "[adblocker settings]\n" (Just "Text") Extension
  language "unfinished filter header" "a.txt" "[uBlock\n" (Just "Text") Extension
  language "other custom element" "a.html" "<emu-player>\n" (Just "HTML") Extension
  language "MiniYAML with a document marker" "a.yaml" "---\n\tkey: 1\n" (Just "YAML") Extension
  content "a.ts" "<?xml version=\"1.0\"?>\n<TS version=\"2.1\">\n" "XML"
  content "a.tsx" "  <?XML version=\"1.0\"?>\n" "XML"
  content "a.tsx" "<?xml  version=\"1.0\"?><tileset/>\n" "XML"
  content "a.tsx" "<?xml\t\nversion=\"1.0\"?><tileset/>\n" "XML"
  content "a.html" "<emu-clause id=\"x\">\n" "Ecmarkup"
  content "a.json" "{\"swagger\": \"2.0\"}\n" "OASv2-json"
  content "a.json" "{\"openapi\":\"3.0.1\"}\n" "OASv3-json"
  content "a.yml" "swagger: '2.0'\n" "OASv2-yaml"
  content "a.yaml" "openapi: 3.0.1\n" "OASv3-yaml"
  content "a.yaml" "Root:\n\tChild: 1\n" "MiniYAML"
  content "a.md" ";; comment\n(define_insn \"x\")\n" "GCC Machine Description"
  content "a.txt" "[Adblock Plus 2.0]\n" "Adblock Filter List"
  content "a.txt" "[uBlock Origin 1.50; AdGuard]\n" "Adblock Filter List"
  content "a.sql" "DO\n$$ BEGIN END $$\n" "PLpgSQL"
  content "a.h" "#import <Foundation/Foundation.h>\n" "Objective-C"
  content "a.h" "namespace a {\n}\n" "C++"
  content "a.h" "# include <vector>\n" "C++"
  content "a.h" "std::string name;\n" "C++"
  content "a.sql" "$$ LANGUAGE  plpgsql;\n" "PLpgSQL"
  content "a.sql" "SELECT * FROM t\nGO\n" "TSQL"
  content "a.sql" "SELECT s.nextval FROM dual;\n" "PLSQL"
  content "a.sql" "END!\n" "SQLPL"
  content "a.properties" "# note\nkey=value\n" "Java Properties"
  content "a.properties" "[part]\nkey=value\n" "INI"
  content "a.rs" "#pragma version(1)\n" "RenderScript"
  content "a.rs" "<?xml version=\"1.0\"?>\n" "XML"
  content "a.cs" "using System.Linq;\n" "C#"
  content "a.cs" "namespace A.B\n{\n}\n" "C#"
  content "a.cs" "!Point methodsFor: 'x'!\n" "Smalltalk"
  content "a.ex" "defmodule A do\nend\n" "Elixir"
  content "a.ex" "public include std/io.e\n" "Euphoria"
  content "a.gd" "extends Node\n\nfunc _ready():\n\tpass\n" "GDScript"
  content "a.gd" "DeclareOperation(\"Size\", [IsGroup]);\n" "GAP"
  content "a.php" "<?php\necho 1;\n" "PHP"
  content "a.php" "<?hh\n" "Hack"
  content "a.pl" "use strict;\n" "Perl"
  content "a.pl" "my $x = $self->name;\n" "Perl"
  content "a.pl" "package A::B 1.0;\n" "Perl"
  content "a.pl" "parent(X) :- child(X).\n" "Prolog"
  content "a.pl" "use v6;\nclass A { }\n" "Raku"
  content "a.sol" "pragma solidity ^0.8.0;\n" "Solidity"
  content "a.sol" "abstract contract A is B, C(1) {\n}\n" "Solidity"
  content "a.sol" "G04*\nD10*\n" "Gerber Image"
  content "a.vim" "vim9script noclear\n" "Vim9 Script"
  usual "a.vim" "Vim script"
  language "mentioned Vim9" "a.vim" "vim9script_x\n" (Just "Vim script") Extension
  neither "a.cs" "using system;\n"
  neither "a.ex" "defmodules A\n"
  neither "a.gd" "pass\n"
  neither "a.php" "plain\n"
  neither "a.pl" "# a :- b\n"
  neither "a.sol" "contracts A {\n"
  neither "a.properties" "plain\n"
  neither "a.rs" "plain\n"
  neither "a.cls" "plain\n"
  let mode = modeOn sample "demo" Unchecked
  check
    "inclusive range"
    ( mode (fromGregorian 2024 2 28) == Just AIAssisted
        && mode (fromGregorian 2024 3 1) == Just AIAssisted
        && mode (fromGregorian 2024 3 2) == Just Independent
    )
  tmp <- getTemporaryDirectory
  checkLedger tmp
  checkHistory tmp
  checkChanges tmp
  bracket (openTempFile tmp "settings.json") (removeFile . fst) $ \(file, handle) -> do
    hClose handle
    writeFile file $
      "{\"ledger\":\"unused\",\"names\":[\"Private\"],"
        ++ "\"sources\":[{\"id\":\"a\",\"paths\":[\"clone\"]}],\"exclusions\":[\"vendor\",\"\\ufffd\"],"
        ++ "\"languages\":[{\"path\":\"\\ufffd.m\",\"language\":\"Mercury\"}]}"
    exact <- load file
    let added path = TextChange Nothing (Just (Side path Regular "x" 1))
        classify = classifyChanges exact . map added
    check "replacement character override preserves Git bytes" $
      classify ["\xef\xbf\xbd.m", "\xff.m"]
        == Right
          [Observation (Just "Mercury") 1 0 Override, Observation Nothing 1 0 Unclassified]
    check "exclusions match valid components independently" $
      classify ["\xef\xbf\xbd/a.hs", "vendor/\xff.hs", "\xff/a.hs"]
        == Right [Observation (Just "Haskell") 1 0 Extension]
    let fixture extra =
          writeFile file $
            "{\"ledger\":\"unused\",\"names\":[\"Private\"],"
              ++ "\"exclusions\":[],\"sources\":[{\"id\":\"a\",\"paths\":[\"clone\"]}"
              ++ extra
              ++ "]}"
    fixture ""
    c <- load file
    check
      "optional settings"
      ( not (excluded c "vendor/x" || coAuthors c)
          && isNothing (modeOn c "a" NoMatch (fromGregorian 2024 1 1))
      )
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
  let activity m =
        Ledger.Activity
          "demo"
          "abc"
          (fromGregorian 2024 3 1)
          Unchecked
          Nothing
          ruleVersion
          [Observation (Just "Haskell") 2 1 m]
  Ledger.withLedger file Ledger.Scan $ \db -> do
    Ledger.setScanStatus db "demo" Ledger.Incomplete
    failed <- try (Ledger.recordCommit db (activity Unclassified)) :: IO (Either SQL.SQLError ())
    check "reject inconsistent classification" (either ((== SQL.ErrorConstraint) . SQL.sqlError) (const False) failed)
    check "failed standalone write rolled back" . not =<< Ledger.completed db "demo" "abc"
    Ledger.recordCommit db (activity Extension)
    Ledger.setDeclaration db "demo" "abc" AIAssisted
    Ledger.setDeclaration db "demo" "abc" Independent
    Ledger.setScanStatus db "demo" Ledger.Complete
  Ledger.withLedger file Ledger.Export $ \db -> do
    check "retry records classification once" . (== (0, [Ledger.Historical ruleVersion (Just "Haskell") "extension" 2 1])) =<< Ledger.classificationHistory db
    check "update declaration" . (== [("demo", "abc", "independent")]) =<< Ledger.declarations db
    check "update scan status" . (== [("demo", Ledger.Complete)]) =<< Ledger.scanStatuses db
    (metrics, gaps) <- fullLedgerMetrics db
    let hs = overall (metrics Map.! "Haskell")
    check "retained language metrics" (null gaps && activeDays hs == 1 && additions hs == 2 && deletions hs == 1)

checkHistory :: FilePath -> IO ()
checkHistory tmp = bracket
  (head . lines <$> readProcess "mktemp" ["-d", tmp </> "history.XXXXXXXX"] "")
  removeDirectoryRecursive
  $ \dir -> withCurrentDirectory dir $ do
    [root, direct, trailer] <- lines <$> readProcess "bash" ["-eu", "-c", fixture] ""
    Ledger.withLedger "ledger.sqlite" Ledger.Scan $ \db -> do
      let run identities enabled = do
            writeFile "history.json" $
              "{\"ledger\":\"ledger.sqlite\"," ++ identities ++ ","
                ++ "\"sources\":[{\"id\":\"repo\",\"paths\":[\"clone\"],\"branch\":\"test\"}],\"coAuthors\":"
                ++ enabled
                ++ "}"
            config <- loadConfig "history.json" >>= either fail pure
            (rows, missing) <- enumerateHistory config db
            pure (sort [token | (_, token, _) <- rows], missing)
          emails = "\"emails\":[\"me@example.org\"]"
      check "ignore graft and malformed messages for direct authors" . (== (sort [root, direct], [])) =<< run emails "false"
      check "retain valid trailers and retry unreadable messages" . (== (sort [root, direct, trailer], ["repo"])) =<< run emails "true"
      check "name-only trailers require valid addresses" . (== ([trailer], ["repo"]))
        =<< run "\"names\":[\"Me\"]" "true"
  where
    -- hash-object preserves invalid bytes that commit-tree might re-encode.
    fixture =
      unlines
        [ "git init -q clone && cd clone",
          "git config trailer.separators =",
          "tree=$(git mktree </dev/null)",
          "commit() {",
          "  { echo tree $tree; if [[ -n $1 ]]; then echo parent $1; fi; if [[ -n ${4:-} ]]; then echo parent $4; fi",
          "    echo \"author Author <$2@example.org> 1700000000 +0000\"",
          "    echo 'committer Builder <b@example.org> 1700000000 +0000'",
          "    printf '\\n%b\\n' \"$3\"; } | git hash-object -w -t commit --stdin",
          "}",
          "root=$(commit '' me root)",
          "direct=$(commit $root me '\\xff')",
          "other=$(commit $root other '\\xff')",
          "bad=$(commit $other other 'subject\\n\\nCo-authored-by: Me <me@.>')",
          "bad=$(commit $bad other 'subject\\n\\nCo-authored-by: Me <me@bad..example>')",
          "tip=$(commit $bad other 'subject\\n\\nReviewed-by : Someone\\n <someone@example.org>\\nCo-authored-by: Me <me@example.org>' $direct)",
          "git update-ref refs/heads/test $tip",
          "echo $tip >.git/info/grafts",
          "printf '%s\\n' $root $direct $tip"
        ]

checkChanges :: FilePath -> IO ()
checkChanges tmp = bracket
  (head . lines <$> readProcess "mktemp" ["-d", tmp </> "changes.XXXXXXXX"] "")
  removeDirectoryRecursive
  $ \dir -> withCurrentDirectory dir $ do
    [root, blob, edit, attrs] <-
      lines
        <$> readProcess
          "bash"
          [ "-eu",
            "-c",
            unlines
              [ "git init -q",
                "echo '*.dat -diff' >.gitattributes",
                "echo ascii >binary.dat",
                "echo readable >plain",
                "git add . && git -c user.name=A -c user.email=a@example.org commit -qm root",
                "git rev-parse HEAD HEAD:binary.dat",
                "echo changed >binary.dat",
                "rm plain && ln -s link plain",
                "git -c user.name=A -c user.email=a@example.org commit -qam edit",
                "git rev-parse HEAD HEAD:.gitattributes",
                "echo '*.dat diff' >.gitattributes",
                "echo 'plain -diff' >.git/info/attributes",
                "git add .gitattributes"
              ]
          ]
          ""
    let run = extractChanges "." root
        object hash = ".git/objects" </> take 2 hash </> drop 2 hash
    original <- run
    check "use committed attributes, ignore checkout, index and local overrides" $ case original of
      Right entries ->
        Binary Nothing (Just "binary.dat") `elem` entries
          && TextChange Nothing (Just (Side "plain" Regular "readable\n" 1)) `elem` entries
      _ -> False
    edited <- extractChanges "." edit
    check "historical attributes and file type change" $ case edited of
      Right entries ->
        Binary (Just "binary.dat") (Just "binary.dat") `elem` entries
          && TextChange (Just (Side "plain" Regular "readable\n" 1)) (Just (Side "plain" Symlink "link" 1)) `elem` entries
      _ -> False
    let retry label hash action expected = do
          renameFile (object hash) "saved"
          missing <- action
          check ("incomplete without " ++ label) $ case missing of
            Left msg -> not (null msg)
            _ -> False
          renameFile "saved" (object hash)
          check ("retry restored " ++ label) . (== expected) =<< action
    retry "attribute-forced binary" blob run original
    retry "old binary" blob (extractChanges "." edit) edited
    retry "unchanged attributes" attrs (extractChanges "." edit) edited

-- Exercise the backend without creating an archive or touching user data.
querySample :: IO [Int32]
querySample = withConnection ":memory:" $ \conn ->
  runBeamSqlite conn $
    runSelectReturningList $
      select $
        pure (val_ 20 + val_ 22 :: QExpr Sqlite s Int32)

newtype Sample = Sample {sampleValue :: Int} deriving (Eq)

sampleSchema :: Fleece.Fleece t => Fleece.Schema t Sample
sampleSchema =
  Fleece.objectNamed "Sample" $
    Fleece.constructor Sample Fleece.#+ Fleece.required "value" sampleValue Fleece.int

encodeSample :: Int -> ByteString
encodeSample = Aeson.encode sampleSchema . Sample

checkBackends :: IO Bool
checkBackends = do
  rows <- querySample
  pure $ case rows of
    [result] -> Aeson.decode sampleSchema (encodeSample (fromIntegral result)) == Right (Sample 42)
    _ -> False
