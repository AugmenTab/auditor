{-# LANGUAGE OverloadedStrings #-}
module Auditor.History (enumerateHistory) where

import Auditor.Config
import Auditor.Ledger (Ledger, completed)
import Control.Concurrent (forkFinally, newEmptyMVar, putMVar, takeMVar)
import Control.Exception (throwIO)
import Control.Monad (filterM, forM)
import qualified Data.ByteString.Char8 as B
import Data.Char (isAlphaNum, isAscii, isSpace, toLower)
import qualified Data.Map.Strict as Map
import qualified Data.Text as T
import Data.Text.Encoding (decodeUtf8')
import Data.Time (Day, utctDay)
import Data.Time.Clock.POSIX (posixSecondsToUTCTime)
import System.Directory (doesPathExist)
import System.Environment (getEnv)
import System.Exit (ExitCode(..))
import System.FilePath ((</>))
import System.IO.Error (tryIOError)
import System.Process
import Text.Read (readMaybe)

type History = (Map.Map String Day, Bool)

enumerateHistory :: Config -> Ledger -> IO ([(String, String, Day)], [String])
enumerateHistory config ledger = do
  results <- forM (sourcePaths config) $ \(source, paths) -> do
    histories <- mapM (repository config) paths
    let candidates = Map.toList (Map.unions (map fst histories))
    pending <- filterM (fmap not . completed ledger source . fst) candidates
    pure ([(source, token, day) | (token, day) <- pending], [source | any snd histories])
  pure (concatMap fst results, concatMap snd results)

repository :: Config -> FilePath -> IO History
repository config path = do
  result <- tryIOError $ do
    -- An explicit git directory also supports bare repositories and gitfiles,
    -- without searching an unavailable path's parents for a different repo.
    worktree <- doesPathExist (path </> ".git")
    let run = git (if worktree then path </> ".git" else path)
    (ok, shallow) <- run ["rev-parse", "--is-shallow-repository"]
    let format = "%H%x00%at%x00%an%x00%ae%x00" ++ if coAuthors config then "%B" else ""
    (clean, bytes) <- run ["log", "--branches", "--remotes", "--no-show-signature",
                           "--no-notes", "--no-patch", "--encoding=UTF-8", "-z", "--format=" ++ format]
    pure (records config (not (ok && clean && shallow == "false\n")) bytes)
  pure (either (const (Map.empty, True)) id result)

-- Whitelist the environment so inherited Git overrides cannot redirect the
-- walk. Deny all transports even on Git versions predating GIT_NO_LAZY_FETCH.
git :: FilePath -> [String] -> IO (Bool, B.ByteString)
git dir args = do
  path <- getEnv "PATH"
  let command = proc "git" (["--no-replace-objects", "--git-dir=" ++ dir,
        "-c", "core.hooksPath=/dev/null", "-c", "advice.graftFileDeprecated=false"] ++ args)
      environment = [("PATH",path), ("GIT_CONFIG_NOSYSTEM","1"), ("HOME","/dev/null"),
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

-- Each tformat record ends in NUL (-z), including the final record. Only
-- decode fields needed for attribution, after separating the raw bytes.
records :: Config -> Bool -> B.ByteString -> History
records config incomplete = go Map.empty incomplete . B.split '\0'
  where
    go found bad [] = (found, bad)
    go found bad [""] = (found, bad)
    go found bad (token:stamp:name:email:message:rest@(_:_)) =
      case (readMaybe (B.unpack stamp) :: Maybe Integer, qualifies name email message) of
        (_, Just False) -> go found bad rest
        (Just seconds, Just True) ->
          let day = utctDay (posixSecondsToUTCTime (fromInteger seconds))
          in go (Map.insert (B.unpack token) day found) bad rest
        _ -> go found True rest
    go found _ _ = (found, True)

    qualifies name email message
      | direct == Just True = Just True
      | not (coAuthors config) = direct
      | otherwise = case decodeUtf8' message of
          Right text | any (uncurry matches) (trailers text) -> Just True
                     | otherwise -> direct
          Left _ -> Nothing
      where
        direct
          | preferEmail (B.null email) = (`elem` authorEmails config) <$> decode email
          | otherwise = (`elem` authorNames config) <$> decode name
    decode = either (const Nothing) (Just . T.unpack) . decodeUtf8'
    preferEmail empty = not (empty || null (authorEmails config))
    matches name email
      | preferEmail (null email) = email `elem` authorEmails config
      | otherwise = name `elem` authorNames config

-- Parse the final blank-line-separated paragraph independently of local
-- trailer.separators, aliases and commands. A subject alone is never a trailer.
trailers :: T.Text -> [(String, String)]
trailers message = case traverse field (unfold block) of
  Just fields | not (null prefix) -> [pair | (key, value) <- fields,
    T.map toLower key == "co-authored-by", Just pair <- [identity value]]
  _ -> []
  where
    blank = T.null . T.strip
    (block, prefix) = break blank (dropWhile blank (reverse (T.lines message)))
    -- In reverse order, indented continuation lines precede their field.
    unfold [] = []
    unfold lines' = case span indented lines' of
      (_, []) -> [""]
      (continuations, line:rest) ->
        T.unwords (line : map T.strip (reverse continuations)) : unfold rest
    indented line = T.isPrefixOf " " line || T.isPrefixOf "\t" line
    field line = do
      let (token, suffix) = T.breakOn ":" line
          key = T.stripEnd token
      value <- T.stripPrefix ":" suffix
      if T.null key || not (T.all (\c -> isAscii c && (isAlphaNum c || c == '-')) key)
        then Nothing else Just (key, T.strip value)
    identity value = do
      let (name, suffix) = T.breakOn "<" value
      email <- T.stripPrefix "<" suffix >>= T.stripSuffix ">"
      let address = T.unpack email
      if blank name || not (isSpace (T.last name)) || T.any (== '>') name
         || not (validEmail address)
        then Nothing else Just (T.unpack (T.strip name), address)

-- Keep trailer addresses consistent with the private Auditor.Config validator.
validEmail :: String -> Bool
validEmail email = case break (== '@') email of
  (user, '@':domain) -> length email <= 254 && length user <= 64
    && dotted (all (\c -> asciiWord c || c `elem` ("!#$%&'*+-/=?^_`{|}~" :: String))) user
    && dotted label domain
  _ -> False
  where
    asciiWord c = isAscii c && isAlphaNum c
    label s = length s <= 63 && head s /= '-' && last s /= '-'
              && all (\c -> asciiWord c || c == '-') s
    dotted valid s = case break (== '.') s of
      ([], _) -> False
      (part, []) -> valid part
      (part, _:rest) -> valid part && dotted valid rest
