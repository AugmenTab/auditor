{-# LANGUAGE OverloadedStrings #-}

module Auditor.History (enumerateHistory, Pending (..), sourceCoverage, HistoryIssue (..)) where

import Auditor.Config
import Auditor.Git (git, gitDirectory)
import Auditor.Ledger (Ledger, completedTokens)
import Control.Monad (forM)
import qualified Data.ByteString.Char8 as B
import Data.Char (isAlphaNum, isAscii, isSpace)
import Data.Either (fromRight)
import Data.Foldable (toList)
import qualified Data.Map.Strict as Map
import Data.Maybe (mapMaybe)
import qualified Data.Set as Set
import qualified Data.Text as T
import Data.Text.Encoding (decodeUtf8')
import Data.Time (Day, utctDay)
import Data.Time.Clock.POSIX (posixSecondsToUTCTime)
import System.IO.Error (tryIOError)
import Text.Read (readMaybe)

data HistoryIssue = MissingSource | Shallow | HistoryFailure deriving (Eq)

type Entries = Map.Map String (Day, AgentCheck)

type History = (Entries, [HistoryIssue])

enumerateHistory :: Config -> Ledger -> IO ([(String, String, Day)], [String])
enumerateHistory config ledger = do
  results <- forM (sourcePaths config) $ \(source, paths) -> do
    (pending, issues) <- sourceCoverage True config ledger source paths
    pure ([(source, token, day) | Pending token day _ _ <- pending], [source | not (null issues)])
  pure (concatMap fst results, concatMap snd results)

data Pending = Pending
  { pendingToken :: String,
    pendingDay :: Day,
    pendingAgent :: AgentCheck,
    candidatePaths :: [FilePath]
  }

sourceCoverage :: Bool -> Config -> Ledger -> String -> [FilePath] -> IO ([Pending], [HistoryIssue])
sourceCoverage includeMerges config ledger source paths = do
  done <- completedTokens ledger source
  histories <- forM paths $ \path -> do
    (entries, bad) <- repository includeMerges config done path
    pure (Map.mapWithKey (\token (day, agent) -> Pending token day agent [path]) entries, bad)
  -- A token addresses the full commit, so aliases agree on everything but paths.
  let combine x y = x {candidatePaths = candidatePaths x ++ candidatePaths y}
  pure (Map.elems (Map.unionsWith combine (map fst histories)), concatMap snd histories)

repository :: Bool -> Config -> Set.Set String -> FilePath -> IO History
repository includeMerges config done path = do
  result <- tryIOError $ do
    -- An explicit git directory also supports bare repositories and gitfiles,
    -- without searching an unavailable path's parents for a different repo.
    dir <- gitDirectory path
    let run = git dir
    (ok, shallow) <- run ["rev-parse", "--is-shallow-repository"]
    let inspect = coAuthors config || detectsAgents config
        format = "%H%x00%at%x00%an%x00%ae%x00" ++ if inspect then "%B" else ""
    (clean, bytes) <-
      run $
        ["log"] ++ ["--no-merges" | not includeMerges]
          ++ [ "--branches",
               "--remotes",
               "--no-show-signature",
               "--no-notes",
               "--no-patch",
               "--encoding=UTF-8",
               "-z",
               "--format=" ++ format
             ]
    let (entries, malformed) = records config done (not clean) bytes
    pure
      ( entries,
        [MissingSource | not ok] ++ [Shallow | shallow == "true\n"]
          ++ [HistoryFailure | ok && (malformed || shallow `notElem` ["false\n", "true\n"])]
      )
  pure (fromRight (Map.empty, [MissingSource]) result)

-- Each tformat record ends in NUL (-z), including the final record. Only
-- decode fields needed for attribution, after separating the raw bytes.
-- Completed commits need no further evidence, readable or not.
records :: Config -> Set.Set String -> Bool -> B.ByteString -> (Entries, Bool)
records config done incomplete = go Map.empty incomplete . B.split '\0'
  where
    go found bad [] = (found, bad)
    go found bad [""] = (found, bad)
    go found bad (token : stamp : name : email : message : rest@(_ : _))
      | Set.member (B.unpack token) done = go found bad rest
      | otherwise =
        case (readMaybe (B.unpack stamp) :: Maybe Integer, qualifies name email credits, agentCheck credits) of
          (_, Just False, _) -> go found bad rest
          (Just seconds, Just True, Just agent) ->
            let day = utctDay (posixSecondsToUTCTime (fromInteger seconds))
             in go (Map.insert (B.unpack token) (day, agent) found) bad rest
          _ -> go found True rest
      where
        -- Nothing means the message cannot be decoded.
        credits = either (const Nothing) (Just . trailers addressable) (decodeUtf8' message)
    go found _ _ = (found, True)

    qualifies name email credits
      | direct == Just True = Just True
      | not (coAuthors config) = direct
      | otherwise = credits >>= \pairs -> if any personal pairs then Just True else direct
      where
        direct
          | isAgent (B.unpack email) = Just False
          | preferEmail (B.null email) = (`elem` authorEmails config) <$> decode email
          | otherwise = (`elem` authorNames config) <$> decode name
    -- Independent of eligibility. Evaluate strictly to release the message.
    agentCheck credits
      | not (detectsAgents config) = Just Unchecked
      | otherwise =
        credits >>= \pairs ->
          Just $! case mapMaybe identified pairs of
            [] -> NoMatch
            found -> Matched $! Set.fromList (concatMap toList found)
    identified (Credit _ name address) = recognize config name address
    isAgent = (`elem` agentAddresses config)
    -- Listed historical aliases are the only malformed addresses accepted.
    addressable address = validEmail address || address `elem` authorEmails config
    decode = either (const Nothing) (Just . T.unpack) . decodeUtf8'
    preferEmail empty = not (empty || null (authorEmails config))
    personal (Credit CoAuthored name (Just email)) = matches name email
    personal _ = False
    matches name email
      | isAgent email = False
      | preferEmail (null email) = email `elem` authorEmails config
      | otherwise = name `elem` authorNames config

data Key = CoAuthored | Assisted

-- A display name and address. Assisted-by may hold only a name.
data Credit = Credit Key String (Maybe String)

-- Parse the final blank-line-separated paragraph independently of local
-- trailer.separators, aliases and commands. A subject alone is never a trailer.
trailers :: (String -> Bool) -> T.Text -> [Credit]
trailers addressable message = case traverse field (unfold block) of
  Just fields
    | not (null prefix) ->
      mapMaybe credit fields
  _ -> []
  where
    blank = T.null . T.strip
    (block, prefix) = break blank (dropWhile blank (reverse (T.lines message)))
    -- In reverse order, indented continuation lines precede their field.
    unfold [] = []
    unfold lines' = case span indented lines' of
      (_, []) -> [""]
      (continuations, line : rest) ->
        T.unwords (line : map T.strip (reverse continuations)) : unfold rest
    indented line = T.isPrefixOf " " line || T.isPrefixOf "\t" line
    field line = do
      let (token, suffix) = T.breakOn ":" line
          key = T.stripEnd token
      value <- T.stripPrefix ":" suffix
      if T.null key || not (T.all (\c -> isAscii c && (isAlphaNum c || c == '-')) key)
        then Nothing
        else Just (key, T.strip value)
    credit (key, value) = case T.toLower key of
      "co-authored-by" -> identity CoAuthored value
      "assisted-by"
        | T.any (`elem` ("<>" :: String)) value -> identity Assisted value
        | not (blank value) -> Just (Credit Assisted (T.unpack value) Nothing)
      _ -> Nothing
    identity key value = do
      let (name, suffix) = T.breakOn "<" value
      email <- T.stripPrefix "<" suffix >>= T.stripSuffix ">"
      let address = T.unpack email
      if unnamed key name || T.any (== '>') name || not (addressable address)
        then Nothing
        else Just (Credit key (T.unpack (T.strip name)) (Just address))
    -- Only Assisted-by may omit the name. Any name ends in a space.
    unnamed Assisted name | T.null name = False
    unnamed _ name = blank name || not (isSpace (T.last name))
