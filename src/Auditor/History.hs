{-# LANGUAGE OverloadedStrings #-}
module Auditor.History (enumerateHistory, enumerateSource, sourceCoverage, HistoryIssue(..)) where

import Auditor.Config
import Auditor.Git (git, gitDirectory)
import Auditor.Ledger (Ledger, completed)
import Control.Monad (filterM, forM)
import qualified Data.ByteString.Char8 as B
import Data.Char (isAlphaNum, isAscii, isSpace, toLower)
import qualified Data.Map.Strict as Map
import qualified Data.Text as T
import Data.Text.Encoding (decodeUtf8')
import Data.Time (Day, utctDay)
import Data.Time.Clock.POSIX (posixSecondsToUTCTime)
import System.IO.Error (tryIOError)
import Text.Read (readMaybe)

data HistoryIssue = MissingSource | Shallow | HistoryFailure deriving Eq

type History = (Map.Map String Day, [HistoryIssue])

enumerateHistory :: Config -> Ledger -> IO ([(String, String, Day)], [String])
enumerateHistory config ledger = do
  results <- forM (sourcePaths config) $ \(source, paths) -> do
    (pending, incomplete) <- enumerateSource config ledger source paths
    pure ([(source, token, day) | (_, token, day) <- pending], [source | incomplete])
  pure (concatMap fst results, concatMap snd results)

-- Keep the originating clone for extraction. Aliases may have different refs.
enumerateSource :: Config -> Ledger -> String -> [FilePath] -> IO ([(FilePath, String, Day)], Bool)
enumerateSource config ledger source paths = do
  (pending, issues) <- sourceCoverage True config ledger source paths
  pure (pending, not (null issues))

sourceCoverage :: Bool -> Config -> Ledger -> String -> [FilePath] -> IO ([(FilePath, String, Day)], [HistoryIssue])
sourceCoverage includeMerges config ledger source paths = do
  histories <- forM paths $ \path -> do
    (entries, bad) <- repository includeMerges config path
    pure (Map.map (\day -> (path, day)) entries, bad)
  let candidates = Map.toList (Map.unions (map fst histories))
  pending <- filterM (fmap not . completed ledger source . fst) candidates
  pure ([(path, token, day) | (token, (path, day)) <- pending], concatMap snd histories)

repository :: Bool -> Config -> FilePath -> IO History
repository includeMerges config path = do
  result <- tryIOError $ do
    -- An explicit git directory also supports bare repositories and gitfiles,
    -- without searching an unavailable path's parents for a different repo.
    dir <- gitDirectory path
    let run = git dir
    (ok, shallow) <- run ["rev-parse", "--is-shallow-repository"]
    let format = "%H%x00%at%x00%an%x00%ae%x00" ++ if coAuthors config then "%B" else ""
    (clean, bytes) <- run $ ["log"] ++ ["--no-merges" | not includeMerges] ++
                           ["--branches", "--remotes", "--no-show-signature",
                           "--no-notes", "--no-patch", "--encoding=UTF-8", "-z", "--format=" ++ format]
    let (entries, malformed) = records config (not clean) bytes
    pure (entries, [MissingSource | not ok] ++ [Shallow | shallow == "true\n"] ++
                   [HistoryFailure | ok && (malformed || shallow `notElem` ["false\n","true\n"])])
  pure (either (const (Map.empty, [MissingSource])) id result)

-- Each tformat record ends in NUL (-z), including the final record. Only
-- decode fields needed for attribution, after separating the raw bytes.
records :: Config -> Bool -> B.ByteString -> (Map.Map String Day, Bool)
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
