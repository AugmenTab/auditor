{-# LANGUAGE OverloadedStrings #-}

module Auditor.Git (git, gitDirectory, runGit, withBatch, Store (..), openStore, sharing, checked, require) where

import Control.Concurrent (forkFinally, newEmptyMVar, putMVar, takeMVar)
import Control.Exception (throwIO)
import Control.Monad (unless)
import qualified Data.ByteString.Char8 as B
import Data.List (intercalate)
import GHC.Foreign (peekCString)
import GHC.IO.Encoding (getFileSystemEncoding)
import System.Directory (doesPathExist, makeAbsolute)
import System.Environment (getEnv)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO (Handle)
import System.Process

gitDirectory :: FilePath -> IO FilePath
gitDirectory path = do
  worktree <- doesPathExist (path </> ".git")
  pure (if worktree then path </> ".git" else path)

-- Whitelist the environment so inherited Git overrides cannot redirect the
-- walk. Deny all transports even on Git versions predating GIT_NO_LAZY_FETCH.
git :: FilePath -> [String] -> IO (Bool, B.ByteString)
git dir args = runGit [] (("--git-dir=" ++ dir) : args)

gitProcess :: [(String, String)] -> [String] -> IO CreateProcess
gitProcess extra args = do
  path <- getEnv "PATH"
  let command =
        proc
          "git"
          ( [ "--no-replace-objects",
              "-c",
              "core.hooksPath=/dev/null",
              "-c",
              "advice.graftFileDeprecated=false"
            ]
              ++ args
          )
      environment =
        extra
          ++ [ ("PATH", path),
               ("GIT_CONFIG_NOSYSTEM", "1"),
               ("HOME", "/dev/null"),
               ("GIT_GRAFT_FILE", "/dev/null"),
               ("GIT_ALLOW_PROTOCOL", ""),
               ("GIT_NO_LAZY_FETCH", "1"),
               ("GIT_OPTIONAL_LOCKS", "0"),
               ("GIT_TERMINAL_PROMPT", "0")
             ]
  pure command {env = Just environment, std_out = CreatePipe, std_err = CreatePipe}

-- The objects of one clone, in the SHA-1 or SHA-256 format.
data Store = Store {clone :: FilePath, format :: String, objects :: FilePath}

openStore :: FilePath -> IO Store
openStore path = do
  dir <- gitDirectory path >>= makeAbsolute
  algorithm <- checked (git dir ["rev-parse", "--show-object-format"])
  require (algorithm `elem` ["sha1\n", "sha256\n"])
  location <- checked (git dir ["rev-parse", "--git-path", "objects"])
  require (B.length location > 1 && B.last location == '\n')
  encoding <- getFileSystemEncoding
  directory <- B.useAsCString (B.init location) (peekCString encoding) >>= makeAbsolute
  pure (Store path (B.unpack (B.init algorithm)) directory)

-- Read one store first, then the others of the same object format. Only
-- objects are shared, never another clone's refs, config or shallow boundary.
sharing :: Store -> [Store] -> [(String, String)]
sharing current stores =
  [ ("GIT_OBJECT_DIRECTORY", objects current),
    ("GIT_ALTERNATE_OBJECT_DIRECTORIES", intercalate ":" alternates)
  ]
  where
    alternates = [quote (objects other) | other <- stores, format other == format current, clone other /= clone current]
    quote path = "\"" ++ concatMap escape path ++ "\""
    escape c
      | c `elem` ("\\\"" :: String) = ['\\', c]
      | otherwise = [c]

checked :: IO (Bool, B.ByteString) -> IO B.ByteString
checked action = do
  (ok, bytes) <- action
  require ok
  pure bytes

require :: Bool -> IO ()
require ok = unless ok (fail "Unavailable or malformed Git data")

withBatch :: [(String, String)] -> FilePath -> (Handle -> Handle -> IO a) -> IO a
withBatch extra work action = do
  command <- gitProcess extra ["-C", work, "cat-file", "--batch"]
  withCreateProcess command {std_in = CreatePipe, std_err = NoStream} $
    \stdinPipe stdoutPipe _ _ -> do
      Just input <- pure stdinPipe
      Just output <- pure stdoutPipe
      action input output

runGit :: [(String, String)] -> [String] -> IO (Bool, B.ByteString)
runGit extra args = do
  command <- gitProcess extra args
  withCreateProcess command $
    \_ stdoutPipe stderrPipe process -> do
      Just output <- pure stdoutPipe
      Just errors <- pure stderrPipe
      -- Git may only warn about a broken ref. Drain both pipes concurrently.
      warnings <- newEmptyMVar
      _ <- forkFinally (B.hGetContents errors) (putMVar warnings)
      bytes <- B.hGetContents output
      diagnostics <- takeMVar warnings >>= either throwIO pure
      status <- waitForProcess process
      pure (status == ExitSuccess && B.null diagnostics, bytes)
