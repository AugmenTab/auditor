{-# LANGUAGE OverloadedStrings #-}

module LanguageAcceptance (main) where

import Auditor.Changes (Change (..), FileMode (..), Side (..), extractChanges)
import Auditor.Config (Config, loadConfig)
import Auditor.Language (Method (..), Observation (Observation), catalogRevision, classifyChanges, ruleVersion)
import Control.Monad (forM_, unless)
import qualified Data.ByteString.Char8 as B
import Data.Char (isHexDigit, isSpace)
import Data.List (isInfixOf, sort)
import System.Environment (getArgs)

check :: String -> Bool -> IO ()
check label ok = unless ok (fail label)

expect :: Config -> String -> [Change] -> [Observation] -> IO ()
expect cfg label changes rows = do
  let result = classifyChanges cfg changes
  check (label ++ " got " ++ show result) (fmap sort result == Right (sort rows))

added :: B.ByteString -> B.ByteString -> Change
added path body = TextChange Nothing (Just (Side path Regular body (length ls)))
  where
    ls = B.lines body

row :: String -> Int -> Int -> Method -> Observation
row lang a d = Observation (Just lang) (fromIntegral a) (fromIntegral d)

unknown :: Int -> Int -> Observation
unknown a d = Observation Nothing (fromIntegral a) (fromIntegral d) Unclassified

main :: IO ()
main = do
  [mode, root, rename, deletion] <- getArgs
  cfg <- loadConfig "config.json" >>= either fail pure
  custom <- loadConfig "custom.json" >>= either fail pure
  notice <- readFile "/build/src/Auditor/Linguist/NOTICE"
  check "Pinned attributed Linguist revision" (length catalogRevision == 40 && all isHexDigit catalogRevision && catalogRevision `isInfixOf` notice)
  check "Missing language rule version" (not (all isSpace ruleVersion))
  let mercury = ":- module example.\n:- interface.\n"
      objc = "@interface Example : NSObject\n@end\n"
      mixed = mercury <> objc
      script = "#!/usr/bin/env python3\nprint(1)\n"
      verify p b lang method = expect cfg (B.unpack p) [added p b] [row lang (length (B.lines b)) 0 method]
  verify "src/Dockerfile" "FROM scratch" "Dockerfile" Filename
  verify "src/a.hs" "x = 1" "Haskell" Extension
  verify "a.py" "x = 1" "Python" Extension
  verify "src/lib.rs" "fn f() {}" "Rust" Syntax
  expect cfg "Inconclusive Rust suffix" [added "src/lib.rs" "uncertain"] [unknown 1 0]
  verify "a.m" mercury "Mercury" Syntax
  verify "b.m" objc "Objective-C" Syntax
  verify "bin/run" script "Python" Shebang
  verify "tool" "# -*- mode: python -*-\npass\n" "Python" Modeline
  verify "other" "pass\n# vim: set ft=python :\n" "Python" Modeline
  forM_ [("x.m", "value = 1;\n"), ("x.m", mixed), ("unknown.zzzunknown", "hello"), ("bin/plain", "text\n#!/usr/bin/python3\n"), ("bin/conflict", "#!/usr/bin/python3\n# -*- mode: ruby -*-\n")] $ \(p, b) ->
    expect cfg "Insufficient or conflicting evidence" [added p b] [unknown (length (B.lines b)) 0]
  expect custom "Exact override" [added "forced.m" mixed, added "sub/forced.m" mixed] [row "Haskell" 4 0 Override, unknown 4 0]
  let ignored = ["generated/a.hs", "src/build/a.py", "dist/a.rs", "vendor/a.hs", "src/node_modules/a.py", "frontend/package-lock.json", "Cargo.lock"]
  expect cfg "Default exclusions" [added p "content" | p <- ignored] []
  expect custom "Replacement exclusions" [added "vendor/a.hs" "x", added "raw-data/a.hs" "x", added "raw-database/a.hs" "x"] [row "Haskell" 1 0 Extension, row "Haskell" 1 0 Extension]
  expect cfg "Binary and empty" [Binary Nothing (Just "binary.py"), added "empty.m" ""] []
  let edit x y a b = TextChange (Just (Side x Regular a 1)) (Just (Side y Regular b 1))
  expect cfg "Side-specific exclusion" [edit "vendor/a.hs" "a.py" "old" "new"] [row "Python" 1 0 Extension]
  expect cfg "Side-specific path" [edit "a.hs" "a.py" "old" "new"] [row "Python" 1 0 Extension, row "Haskell" 0 1 Extension]
  expect cfg "Full content outside changed lines" [edit "a.m" "a.m" (mercury <> "old") (objc <> "new")] [row "Mercury" 0 1 Syntax, row "Objective-C" 1 0 Syntax]
  expect cfg "Separate unresolved volumes" [edit "a.m" "a.m" "old" "new", added "x.m" mixed, added "ok.hs" "x"] [unknown 0 1, unknown 1 0, unknown 4 0, row "Haskell" 1 0 Extension]
  case classifyChanges cfg [added "run.py" "#!/usr/bin/python3\n# -*- mode: python -*-\npass\n"] of
    Right [Observation (Just "Python") 3 0 m] -> check "Missing agreeing-hint provenance" (m `elem` [Shebang, Modeline, Extension])
    _ -> fail "Agreeing hints duplicated or lost volume"
  -- Side requires both path and blob. A Gitlink is never a blob.
  case classifyChanges cfg [added "ok.hs" "x", TextChange Nothing (Just (Side "new.py" Gitlink "x" 1))] of
    Left msg | not (null msg) -> pure ()
    _ -> fail "Invalid input returned partial counts"
  let historical oid = do
        result <- extractChanges "repo" oid
        pure (result >>= classifyChanges cfg)
      testCommit oid rows = do
        actual <- historical oid
        check ("Historical side classification " ++ show actual) (fmap sort actual == Right (sort rows))
  if mode == "missing"
    then do
      result <- historical rename
      case result of
        Left msg | not (null msg) -> pure ()
        _ -> fail "Missing historical blob was treated as complete"
    else do
      testCommit root [row "Mercury" 22 0 Syntax]
      testCommit rename [row "Mercury" 0 2 Syntax, row "Objective-C" 2 0 Syntax]
      testCommit deletion [row "Objective-C" 0 22 Syntax]
