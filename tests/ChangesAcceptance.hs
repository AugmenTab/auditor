{-# LANGUAGE OverloadedStrings #-}
module Main where
import Auditor.Changes (Change(..), extractChanges)
import Auditor.Config (loadConfig)
import Auditor.History (enumerateHistory)
import Auditor.Ledger (Operation(..), completedTokens, withLedger)
import Control.Monad (unless, forM_)
import qualified Data.ByteString.Char8 as B
import Data.List (sort)
import System.Environment (getArgs)

readCommit :: String -> IO (Either String [Change])
readCommit = extractChanges "local copy"

main :: IO ()
main = do
  [mode,root,edit,rename,pureRename,del,side,merge] <- getArgs
  let p = "odd name\tpart\nfile.hs"
      q = "new\n path.hs"
      f = "final.hs"
      prefix = ["import Orville","private-fixture-9817"]
      middle = ["keep one","keep two","keep three"]
      plus = ["+++ value","+++ value"]
      a = prefix ++ ["old"] ++ middle ++ ["end"]
      b = prefix ++ plus ++ middle ++ ["end"]
      c = prefix ++ plus ++ middle ++ ["last"]
      old = Just (B.intercalate "\n" a)
      edited = Just (B.intercalate "\n" b)
      renamed = Just (B.unlines c)
      text :: Maybe B.ByteString -> Maybe B.ByteString -> (Int,Int) -> Maybe B.ByteString -> Maybe B.ByteString -> [B.ByteString] -> [B.ByteString] -> Change
      text x y n = Change x y (Just n)
      normalize (Change x y Nothing _ _ adds subs) = Change x y Nothing Nothing Nothing adds subs
      normalize entry = entry
      expect label oid expected = do
        result <- readCommit oid
        unless (fmap (sort . map normalize) result == Right (sort expected)) (fail label)
      incomplete oid = do
        result <- readCommit oid
        case result of
          Left msg | not (null msg) -> pure ()
          _ -> fail "Missing object must be explicitly incomplete"
  withLedger "activity.sqlite" Scan $ \ledger -> do
    if mode == "missing" then mapM_ incomplete [edit,rename] else do
      cfg <- loadConfig "config.json" >>= either fail pure
      (found,bad) <- enumerateHistory cfg ledger
      unless (null bad) (fail "Unexpected incomplete history")
      forM_ [root,edit,rename,pureRename,del,side] $ \oid ->
        unless (oid `elem` [h | ("one",h,_) <- found]) (fail "Lost reachable ordinary commit")
      expect "Root, binary, empty or odd path" root
        [text Nothing (Just p) (7,0) Nothing old a [],
         Change Nothing (Just "binary") Nothing Nothing Nothing [] [],
         text Nothing (Just "empty.m") (0,0) Nothing (Just "") [] []]
      expect "Ordinary edit or context leakage" edit [text (Just p) (Just p) (2,1) old edited plus ["old"]]
      expect "Edited rename" rename [text (Just p) (Just q) (1,1) edited renamed ["last"] ["end"]]
      expect "Unchanged rename" pureRename [text (Just q) (Just f) (0,0) renamed renamed [] []]
      expect "Deleted historical file" del [text (Just f) Nothing (0,8) renamed Nothing [] c]
      expect "Side branch" side [text Nothing (Just "side") (1,0) Nothing (Just "side text\n") ["side text"] []]
      expect "Merge stats must be omitted" merge []
      incomplete (replicate 40 'a')
    rows <- completedTokens ledger "one"
    unless (null rows) (fail "Extraction persisted activity")
