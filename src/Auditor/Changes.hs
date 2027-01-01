{-# LANGUAGE OverloadedStrings #-}

module Auditor.Changes (Change (..), Side (..), FileMode (..), Extractor, extractChanges, withExtractors) where

import Auditor.Git (git, gitDirectory, runGit, withBatch)
import Control.Exception (bracket)
import Control.Monad (forM_, unless, void, when)
import qualified Data.ByteString.Char8 as B
import Data.Char (isHexDigit)
import Data.IORef
import Data.List (intercalate)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Data.Maybe (catMaybes, fromMaybe)
import GHC.Foreign (peekCString)
import GHC.IO.Encoding (getFileSystemEncoding)
import System.Directory (getTemporaryDirectory, makeAbsolute, removeDirectoryRecursive)
import System.FilePath ((</>))
import System.IO (Handle, hFlush)
import System.IO.Error (tryIOError)
import System.Posix.Temp (mkdtemp)

type Bytes = B.ByteString

type Run = [String] -> IO Bytes

type ReadObject = Bytes -> Bytes -> IO Bytes

type Extractor = FilePath -> String -> IO (Either String (Maybe [Change]))

data FileMode = Regular | Symlink | Gitlink deriving (Eq, Ord, Show)

data Side = Side
  { sidePath :: Bytes,
    sideMode :: FileMode,
    contents :: Bytes,
    changedLines :: Int
  }
  deriving (Eq, Ord)

data Change
  = Binary {binaryFrom :: Maybe Bytes, binaryTo :: Maybe Bytes}
  | TextChange {before :: Maybe Side, after :: Maybe Side}
  deriving (Eq, Ord)

data Store = Store {clone :: FilePath, format :: String, objects :: FilePath}

store :: FilePath -> IO Store
store path = do
  dir <- gitDirectory path >>= makeAbsolute
  algorithm <- checked (git dir ["rev-parse", "--show-object-format"])
  require (algorithm `elem` ["sha1\n", "sha256\n"])
  location <- checked (git dir ["rev-parse", "--git-path", "objects"])
  require (B.length location > 1 && B.last location == '\n')
  encoding <- getFileSystemEncoding
  directory <- B.useAsCString (B.init location) (peekCString encoding) >>= makeAbsolute
  pure (Store path (B.unpack (B.init algorithm)) directory)

extractChanges :: FilePath -> String -> IO (Either String [Change])
extractChanges repo oid = withExtractors [repo] (Set.singleton repo) $ \extract ->
  fmap (fromMaybe []) <$> extract repo oid

-- Scope scratch indexes and batch readers to this logical source. Only use
-- alternate stores with the same object format. Never share a clone's config,
-- working tree, index, hooks or info/attributes.
withExtractors :: [FilePath] -> Set.Set FilePath -> (Extractor -> IO a) -> IO a
withExtractors paths active action = do
  stores <- catMaybes <$> mapM (fmap (either (const Nothing) Just) . tryIOError . store) paths
  let open readers [] = action $ \path oid -> case lookup path readers of
        Nothing -> pure (Left unavailable)
        Just readCommit -> either (const (Left unavailable)) Right <$> tryIOError (readCommit oid)
      open readers (current : rest) =
        withReader current stores $ \reader -> open ((clone current, reader) : readers) rest
  -- An alias with no pending commits may still hold a required blob.
  -- Only candidate origins need a scratch index and batch reader.
  open [] [s | s <- stores, Set.member (clone s) active]
  where
    unavailable = "Incomplete historical Git change data"

withReader :: Store -> [Store] -> ((String -> IO (Maybe [Change])) -> IO a) -> IO a
withReader current stores action = do
  tmp <- getTemporaryDirectory
  bracket (mkdtemp (tmp </> "auditor.")) removeDirectoryRecursive $ \work -> do
    let alternates =
          [ quote (objects other) | other <- stores, format other == format current, clone other /= clone current
          ]
        environment =
          [ ("GIT_OBJECT_DIRECTORY", objects current),
            ("GIT_ATTR_NOSYSTEM", "1"),
            ("GIT_ALTERNATE_OBJECT_DIRECTORIES", intercalate ":" alternates)
          ]
        run args = checked $ runGit environment (["-C", work] ++ args)
    void $ checked $ runGit [] ["-C", work, "init", "-q", "--template=", "--object-format=" ++ format current]
    withBatch environment work $ \input output -> do
      readObject <- batchReader input output
      action (extractCommit run readObject)
  where
    quote path = "\"" ++ concatMap escape path ++ "\""
    escape c
      | c `elem` ("\\\"" :: String) = ['\\', c]
      | otherwise = [c]

-- Consume exactly the advertised byte count and delimiter, including for
-- binary blobs. Bound retention of recurring small objects to two MiB.
batchReader :: Handle -> Handle -> IO ReadObject
batchReader input output = do
  cache <- newIORef Map.empty
  pure $ \kind oid -> do
    require (B.length oid `elem` [40, 64] && B.all isHexDigit oid)
    saved <- readIORef cache
    case Map.lookup (kind, oid) saved of
      Just body -> pure body
      Nothing -> do
        B.hPutStrLn input oid
        hFlush input
        [hash, actual, size] <- B.words <$> B.hGetLine output
        require (hash == oid && actual == kind)
        Just (n, "") <- pure (B.readInt size)
        require (n >= 0)
        body <- B.hGet output n
        delimiter <- B.hGet output 1
        require (B.length body == n && delimiter == "\n")
        when (kind == "blob" && n <= 65536) $
          writeIORef cache
            $! Map.insert
              (kind, B.copy oid)
              body
              (if Map.size saved < 32 then saved else Map.empty)
        pure body

checked :: IO (Bool, Bytes) -> IO Bytes
checked action = do
  (ok, bytes) <- action
  require ok
  pure bytes

require :: Bool -> IO ()
require ok = unless ok (fail "Unavailable or malformed Git data")

extractCommit :: Run -> ReadObject -> String -> IO (Maybe [Change])
extractCommit run get oid = do
  -- A shallow boundary can hide actual parents from log --no-merges.
  commit <- get "commit" (B.pack oid)
  let headers = takeWhile (not . B.null) (B.lines commit)
  case filter (B.isPrefixOf "parent ") headers of
    _ : _ : _ -> pure Nothing
    _ -> do
      -- An empty worktree uses the historical index for attributes.
      void $ run ["read-tree", "--reset", oid]
      diff <-
        run
          [ "diff-tree",
            "--root",
            "--no-commit-id",
            "-r",
            "-M",
            "-l0",
            "--no-ext-diff",
            "--no-textconv",
            "--raw",
            "--numstat",
            "-z",
            oid
          ]
      entries <- rawEntries [] (B.split '\0' diff)
      let paths = [filePath ref | (entry, _) <- entries, Just ref <- [oldFile entry, newFile entry]]
      unless (null paths) (validateAttributes run get paths)
      Just <$> mapM (change get) entries

-- Git can silently fall back to defaults for a missing attribute blob.
validateAttributes :: Run -> ReadObject -> [Bytes] -> IO ()
validateAttributes run get paths = do
  files <- run ["ls-files", "--stage", "-z", "--", ".gitattributes", "*/.gitattributes"]
  forM_ (filter (not . B.null) (B.split '\0' files)) $ \file -> do
    let (meta, name) = B.break (== '\t') file
        directory = B.dropEnd (B.length ".gitattributes") (B.drop 1 name)
    [mode, hash, _] <- pure (B.words meta)
    when (mode /= "160000" && any (B.isPrefixOf directory) paths) $ void (get "blob" hash)

data FileRef = FileRef {filePath :: Bytes, fileMode :: FileMode, fileHash :: Bytes}

data Entry = Entry {oldFile :: Maybe FileRef, newFile :: Maybe FileRef}

fileRef :: Bytes -> Bytes -> Bytes -> IO (Maybe FileRef)
fileRef mode hash path = case mode of
  "000000" -> pure Nothing
  "160000" -> ref Gitlink
  "120000" -> ref Symlink
  "100644" -> ref Regular
  "100755" -> ref Regular
  _ -> fail "Invalid mode"
  where
    ref kind = pure (Just (FileRef path kind hash))

-- Raw records and numstat records occur in the same order. Consume paths
-- by arity so even tabs, newlines and leading colons are ordinary bytes.
rawEntries :: [Entry] -> [Bytes] -> IO [(Entry, Maybe (Int, Int))]
rawEntries acc (header : path : rest) | B.isPrefixOf ":" header = do
  [from, to, old, new, status] <- pure (B.words (B.tail header))
  Just (code, _) <- pure (B.uncons status)
  (target, more) <- case code of
    'R' | dest : xs <- rest -> pure (dest, xs)
    _ | code `elem` ("ADMT" :: String) -> pure (path, rest)
    _ -> fail "Invalid raw diff"
  entry <- Entry <$> fileRef from old path <*> fileRef to new target
  rawEntries (entry : acc) more
rawEntries acc fields = stats (reverse acc) fields
  where
    stats [] [] = pure []
    stats [] [""] = pure []
    stats (entry : entries) (record : rest) = do
      let (added, suffix) = B.break (== '\t') record
          (removed, path) = B.break (== '\t') (B.drop 1 suffix)
      require (not (B.null path))
      counts <-
        if added == "-" && removed == "-"
          then pure Nothing
          else do
            Just (a, "") <- pure (B.readInt added)
            Just (d, "") <- pure (B.readInt removed)
            pure (Just (a, d))
      more <- stats entries (if path == "\t" then drop 2 rest else rest)
      pure ((entry, counts) : more)
    stats _ _ = fail "Invalid numstat"

-- A type change can have a Gitlink on just one side. Discard only that
-- side's synthetic line, and require real blobs even for forced binaries.
change :: ReadObject -> (Entry, Maybe (Int, Int)) -> IO Change
change get (Entry old new, counts) = do
  let (a, d) = fromMaybe (0, 0) counts
      load _ Nothing = pure Nothing
      load _ (Just FileRef {fileMode = Gitlink}) = pure Nothing
      load n (Just ref) = do
        body <- get "blob" (fileHash ref)
        pure (Just (Side (filePath ref) (fileMode ref) body n))
  left <- load d old
  right <- load a new
  pure $ case counts of
    Nothing -> Binary (sidePath <$> left) (sidePath <$> right)
    Just _ -> TextChange left right
