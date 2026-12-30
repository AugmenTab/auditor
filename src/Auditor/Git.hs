module Auditor.Git (git, gitDirectory, runGit) where

import qualified Data.ByteString.Char8 as B
import Control.Concurrent (forkFinally, newEmptyMVar, putMVar, takeMVar)
import Control.Exception (throwIO)
import System.Directory (doesPathExist)
import System.Environment (getEnv)
import System.Exit (ExitCode(..))
import System.FilePath ((</>))
import System.Process

gitDirectory :: FilePath -> IO FilePath
gitDirectory path = do
  worktree <- doesPathExist (path </> ".git")
  pure (if worktree then path </> ".git" else path)

-- Whitelist the environment so inherited Git overrides cannot redirect the
-- walk. Deny all transports even on Git versions predating GIT_NO_LAZY_FETCH.
git :: FilePath -> [String] -> IO (Bool, B.ByteString)
git dir args = runGit [] (("--git-dir=" ++ dir) : args)

runGit :: [(String,String)] -> [String] -> IO (Bool, B.ByteString)
runGit extra args = do
  path <- getEnv "PATH"
  let command = proc "git" (["--no-replace-objects",
        "-c", "core.hooksPath=/dev/null", "-c", "advice.graftFileDeprecated=false"] ++ args)
      environment = extra ++ [("PATH",path), ("GIT_CONFIG_NOSYSTEM","1"), ("HOME","/dev/null"),
        ("GIT_GRAFT_FILE","/dev/null"), ("GIT_ALLOW_PROTOCOL",""), ("GIT_NO_LAZY_FETCH","1"),
        ("GIT_OPTIONAL_LOCKS","0"), ("GIT_TERMINAL_PROMPT","0")]
  withCreateProcess command { env = Just environment, std_out = CreatePipe, std_err = CreatePipe } $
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
