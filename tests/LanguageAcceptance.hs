{-# LANGUAGE OverloadedStrings #-}
module Main where
import Auditor.Changes (Change(..), extractChanges)
import Auditor.Config (Config, loadConfig)
import Auditor.Language (Observation(..), methodName, classifyChanges, catalogRevision, ruleVersion)
import Control.Monad (unless, forM_)
import qualified Data.ByteString.Char8 as B
import Data.Char (isHexDigit, isSpace)
import Data.List (isInfixOf, sort)
import System.Environment (getArgs)

-- Each tuple is (language, additions, deletions, method, rule version).
type Row = (Maybe String, Int, Int, String, String)
classify :: Config -> [Change] -> Either String [Row]
classify cfg changes = map asRow <$> classifyChanges cfg changes
  where asRow (Observation lang a d m) = (lang,fromIntegral a,fromIntegral d,methodName m,ruleVersion)

check :: String -> Bool -> IO ()
check label ok = unless ok (fail label)

expect :: Config -> String -> [Change] -> [Row] -> IO ()
expect cfg label changes rows = do
  let result = classify cfg changes
  check (label ++ " got " ++ show result) (fmap sort result == Right (sort rows))

added :: B.ByteString -> B.ByteString -> Change
added path body = Change Nothing (Just path) (Just (length ls,0)) Nothing (Just body) ls []
  where ls = B.lines body

row :: String -> Int -> Int -> String -> Row
row lang a d method = (Just lang,a,d,method,ruleVersion)
unknown :: Int -> Int -> Row
unknown a d = (Nothing,a,d,"unclassified",ruleVersion)

main :: IO ()
main = do
  [mode,root,rename,deletion] <- getArgs
  cfg <- loadConfig "config.json" >>= either fail pure
  custom <- loadConfig "custom.json" >>= either fail pure
  notice <- readFile "/build/src/Auditor/Linguist/NOTICE"
  check "Pinned attributed Linguist revision" (length catalogRevision == 40 && all isHexDigit catalogRevision && catalogRevision `isInfixOf` notice)
  check "Missing language rule version" (any (not . isSpace) ruleVersion)
  let mercury = ":- module example.\n:- interface.\n"
      objc = "@interface Example : NSObject\n@end\n"
      mixed = mercury <> objc
      script = "#!/usr/bin/env python3\nprint(1)\n"
      one p b = added p b
      verify p b lang method = expect cfg (B.unpack p) [one p b] [row lang (length (B.lines b)) 0 method]
  verify "src/Dockerfile" "FROM scratch" "Dockerfile" "filename"
  verify "src/a.hs" "x = 1" "Haskell" "extension"
  verify "a.py" "x = 1" "Python" "extension"
  verify "src/lib.rs" "fn f() {}" "Rust" "extension"
  verify "a.m" mercury "Mercury" "syntax"
  verify "b.m" objc "Objective-C" "syntax"
  verify "bin/run" script "Python" "shebang"
  verify "tool" "# -*- mode: python -*-\npass\n" "Python" "modeline"
  verify "other" "pass\n# vim: set ft=python :\n" "Python" "modeline"
  forM_ [("x.m","value = 1;\n"),("x.m",mixed),("unknown.zzzunknown","hello"),("bin/plain","text\n#!/usr/bin/python3\n"),("bin/conflict","#!/usr/bin/python3\n# -*- mode: ruby -*-\n")] $ \(p,b) ->
    expect cfg "Insufficient or conflicting evidence" [one p b] [unknown (length (B.lines b)) 0]
  expect custom "Exact override" [one "forced.m" mixed,one "sub/forced.m" mixed] [row "Haskell" 4 0 "override",unknown 4 0]
  let ignored = ["generated/a.hs","src/build/a.py","dist/a.rs","vendor/a.hs","src/node_modules/a.py","frontend/package-lock.json","Cargo.lock"]
  expect cfg "Default exclusions" [one p "content" | p <- ignored] []
  expect custom "Replacement exclusions" [one "vendor/a.hs" "x",one "raw-data/a.hs" "x",one "raw-database/a.hs" "x"] [row "Haskell" 1 0 "extension",row "Haskell" 1 0 "extension"]
  expect cfg "Binary and empty" [Change Nothing (Just "binary.py") Nothing Nothing (Just "a\0b") [] [],one "empty.m" ""] []
  let edit x y a b = Change (Just x) (Just y) (Just (1,1)) (Just a) (Just b) ["new"] ["old"]
  expect cfg "Side-specific exclusion" [edit "vendor/a.hs" "a.py" "old" "new"] [row "Python" 1 0 "extension"]
  expect cfg "Side-specific path" [edit "a.hs" "a.py" "old" "new"] [row "Python" 1 0 "extension",row "Haskell" 0 1 "extension"]
  expect cfg "Full content outside changed lines" [edit "a.m" "a.m" (mercury <> "old") (objc <> "new")] [row "Mercury" 0 1 "syntax",row "Objective-C" 1 0 "syntax"]
  expect cfg "Separate unresolved volumes" [edit "a.m" "a.m" "old" "new",one "x.m" mixed,one "ok.hs" "x"] [unknown 0 1,unknown 1 0,unknown 4 0,row "Haskell" 1 0 "extension"]
  case classify cfg [one "run.py" "#!/usr/bin/python3\n# -*- mode: python -*-\npass\n"] of
    Right [(Just "Python",3,0,m,v)] -> check "Missing agreeing-hint provenance" (m `elem` ["shebang","modeline","extension"] && v == ruleVersion)
    _ -> fail "Agreeing hints duplicated or lost volume"
  forM_ [Change (Just "old.hs") Nothing (Just (0,1)) Nothing Nothing [] ["x"],Change Nothing (Just "new.py") (Just (1,0)) Nothing Nothing ["x"] []] $ \bad ->
    case classify cfg [one "ok.hs" "x",bad] of
      Left msg | not (null msg) -> pure ()
      _ -> fail "Incomplete input returned partial counts"
  let historical oid = do
        result <- extractChanges "repo" oid
        pure (result >>= classify cfg)
      testCommit oid rows = do
        actual <- historical oid
        check ("Historical side classification " ++ show actual) (fmap sort actual == Right (sort rows))
  if mode == "missing" then do
    result <- historical rename
    case result of
      Left msg | not (null msg) -> pure ()
      _ -> fail "Missing historical blob was treated as complete"
  else do
    testCommit root [row "Mercury" 22 0 "syntax"]
    testCommit rename [row "Mercury" 0 2 "syntax",row "Objective-C" 2 0 "syntax"]
    testCommit deletion [row "Objective-C" 0 22 "syntax"]
