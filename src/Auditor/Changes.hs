{-# LANGUAGE OverloadedStrings #-}
module Auditor.Changes (Change(..), extractChanges, extractNonMerge) where

import Auditor.Git (git, gitDirectory, runGit)
import Control.Exception (bracket)
import Control.Monad (forM_, unless, void, when)
import qualified Data.ByteString.Char8 as B
import Data.Char (isHexDigit)
import GHC.Foreign (peekCString)
import GHC.IO.Encoding (getFileSystemEncoding)
import System.Directory (getTemporaryDirectory, makeAbsolute, removeDirectoryRecursive)
import System.FilePath ((</>))
import System.IO.Error (tryIOError)
import System.Posix.Temp (mkdtemp)

type Bytes = B.ByteString

data Change = Change (Maybe Bytes) (Maybe Bytes) (Maybe (Int, Int))
                     (Maybe Bytes) (Maybe Bytes) [Bytes] [Bytes]
  deriving (Eq, Ord)

extractChanges :: FilePath -> String -> IO (Either String [Change])
extractChanges repo oid = fmap (maybe [] id) <$> extractNonMerge repo oid

-- A shallow boundary can hide parents from log --no-merges. Check the
-- actual headers and distinguish a merge from an empty ordinary commit.
extractNonMerge :: FilePath -> String -> IO (Either String (Maybe [Change]))
extractNonMerge repo oid = do
  result <- tryIOError $ do
    dir <- gitDirectory repo >>= makeAbsolute
    format <- checked (git dir ["rev-parse", "--show-object-format"])
    require (all isHexDigit oid && (format, length oid) `elem` [("sha1\n",40),("sha256\n",64)])
    location <- checked (git dir ["rev-parse", "--git-path", "objects"])
    require (B.length location > 1 && B.last location == '\n')
    encoding <- getFileSystemEncoding
    objects <- B.useAsCString (B.init location) (peekCString encoding) >>= makeAbsolute
    tmp <- getTemporaryDirectory
    let create = mkdtemp (tmp </> "auditor.")
    bracket create removeDirectoryRecursive $ \work -> do
      -- Share only the object store. An empty worktree makes Git fall back
      -- to the commit's index for attributes, even before --attr-source.
      let run args = checked $ runGit [("GIT_OBJECT_DIRECTORY",objects),
            ("GIT_ATTR_NOSYSTEM","1")] (["-C",work] ++ args)
      void $ checked $ runGit [] ["-C",work,"init","-q","--template=",
        "--object-format=" ++ B.unpack (B.init format)]
      extract run oid
  pure $ either (const (Left "Incomplete historical Git change data")) Right result

checked :: IO (Bool, Bytes) -> IO Bytes
checked action = do
  (ok, bytes) <- action
  require ok
  pure bytes

require :: Bool -> IO ()
require ok = unless ok (fail "Unavailable or malformed Git data")

type Run = [String] -> IO Bytes

extract :: Run -> String -> IO (Maybe [Change])
extract run oid = do
  kind <- run ["cat-file","-t",oid]
  require (kind == "commit\n")
  commit <- run ["cat-file","commit",oid]
  let headers = takeWhile (not . B.null) (B.lines commit)
  case filter (B.isPrefixOf "parent ") headers of
    _:_:_ -> pure Nothing
    _ -> fmap Just $ do
      void $ run ["read-tree",oid]
      diff <- run ["diff-tree","--root","--no-commit-id","-r","-M","-l0",
        "--no-ext-diff","--no-textconv","--raw","--numstat","-z","-U0",
        "--output-indicator-new=>","--output-indicator-old=<",oid]
      if B.null diff then pure [] else do
        let (records, suffix) = B.breakSubstring "\0\0" diff
        entries <- rawEntries [] (B.split '\0' records)
        validateAttributes run [path | (Entry from to _ _ _, _) <- entries, Just path <- [from,to]]
        changes run entries (B.lines (B.drop 2 suffix))

-- Git silently falls back to default attributes if an indexed attribute
-- file is missing. Verify the files on the affected paths independently.
validateAttributes :: Run -> [Bytes] -> IO ()
validateAttributes run paths = do
  files <- run ["ls-files","--stage","-z","--",".gitattributes","*/.gitattributes"]
  forM_ (filter (not . B.null) (B.split '\0' files)) $ \file -> do
    let (meta, name) = B.break (== '\t') file
        directory = B.dropEnd (B.length ".gitattributes") (B.drop 1 name)
    [_,hash,_] <- pure (B.words meta)
    when (any (B.isPrefixOf directory) paths) $ void (run ["cat-file","blob",B.unpack hash])

-- Raw records and numstat records occur in the same order. Consume paths
-- by arity so even tabs, newlines and leading colons are ordinary bytes.
data Entry = Entry (Maybe Bytes) (Maybe Bytes) (Maybe Bytes) (Maybe Bytes) Char

rawEntries :: [Entry] -> [Bytes] -> IO [(Entry, Maybe (Int,Int))]
rawEntries acc (header:path:rest) | B.isPrefixOf ":" header = do
  [_,_,old,new,status] <- pure (B.words header)
  Just (code,_) <- pure (B.uncons status)
  let same = Just path
      next from to = rawEntries (Entry from to (old <$ from) (new <$ to) code : acc)
  case code of
    'A' -> next Nothing same rest
    'D' -> next same Nothing rest
    'R' | target:more <- rest -> next same (Just target) more
    'M' -> next same same rest
    'T' -> next same same rest
    _ -> fail "Invalid raw diff"
rawEntries acc fields = stats (reverse acc) fields
  where
    stats [] [] = pure []
    stats (entry:entries) (record:rest) = do
      let (added, suffix) = B.break (== '\t') record
          (removed, path) = B.break (== '\t') (B.drop 1 suffix)
      require (not (B.null path))
      counts <- if added == "-" && removed == "-" then pure Nothing else do
        Just (a, "") <- pure (B.readInt added)
        Just (d, "") <- pure (B.readInt removed)
        pure (Just (a,d))
      more <- stats entries (if path == "\t" then drop 2 rest else rest)
      pure ((entry,counts):more)
    stats _ _ = fail "Invalid numstat"

-- Git emits two patches (delete and add) for a single type change.
-- Custom line indicators keep source punctuation distinct from headers.
changes :: Run -> [(Entry, Maybe (Int,Int))] -> [Bytes] -> IO [Change]
changes _ [] rows = require (null rows) >> pure []
changes run ((Entry from to old new code, counts):entries) rows = do
  let boundary = B.isPrefixOf "diff --git "
      takePatch (header:body) | boundary header = pure (break boundary body)
      takePatch _ = fail "Missing patch"
  (first, rest) <- takePatch rows
  (second, more) <- if code == 'T' then takePatch rest else pure ([],rest)
  let patch = first ++ second
  -- Attribute-forced binary diffs may succeed without opening either blob.
  let blob hash = run ["cat-file","blob",B.unpack hash]
  before <- traverse blob old
  after <- traverse blob new
  result <- case counts of
    Nothing -> pure (Change from to Nothing Nothing Nothing [] [])
    Just pair -> do
      let edits marker = [line | row <- patch, Just line <- [B.stripPrefix marker row]]
          added = edits ">"
          removed = edits "<"
      require (pair == (length added,length removed))
      pure (Change from to counts before after added removed)
  (result:) <$> changes run entries more
