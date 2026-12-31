module Auditor.Git (git, gitDirectory, runGit, withBatch) where

import Control.Concurrent (forkFinally, newEmptyMVar, putMVar, takeMVar)
import Control.Exception (throwIO)
import qualified Data.ByteString.Char8 as B
import System.Directory (doesPathExist)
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
