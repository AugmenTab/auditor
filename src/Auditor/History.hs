{-# LANGUAGE OverloadedStrings #-}

module Auditor.History (enumerateHistory, Pending (..), sourceCoverage, HistoryIssue (..)) where

import Auditor.Config
import Auditor.Git (Store (..), checked, git, gitDirectory, openStore, runGit, sharing)
import Auditor.Ledger (Ledger, completedTokens)
import Control.Monad (forM)
import qualified Data.ByteString.Char8 as B
import Data.Char (isAlphaNum, isAscii, isSpace)
import Data.Either (fromRight)
import Data.Foldable (toList)
import qualified Data.Map.Strict as Map
import Data.Maybe (catMaybes, mapMaybe)
import qualified Data.Set as Set
import qualified Data.Text as T
import Data.Text.Encoding (decodeUtf8', encodeUtf8)
import Data.Time (Day, utctDay)
import Data.Time.Clock.POSIX (posixSecondsToUTCTime)
import Foreign.C.Error (Errno (..), eNOENT, eNOTDIR)
import GHC.Foreign (peekCString)
import GHC.IO.Encoding (getFileSystemEncoding)
import GHC.IO.Exception (ioe_errno)
import System.IO.Error (tryIOError)
import System.Posix.Files (getSymbolicLinkStatus, isDirectory)
import Text.Read (readMaybe)

data HistoryIssue = MissingSource | Shallow | MissingBranch | BranchFailure | HistoryFailure deriving (Eq)

type Entries = Map.Map String (Day, AgentCheck)

enumerateHistory :: Config -> Ledger -> IO ([(String, String, Day)], [String])
enumerateHistory config ledger = do
  results <- forM (sourcePaths config) $ \(source, paths) -> do
    (pending, issues) <- sourceCoverage True config ledger source paths
    pure ([(source, token, day) | Pending token day _ <- pending], [source | not (null issues)])
  pure (concatMap fst results, concatMap snd results)

data Pending = Pending
  { pendingToken :: String,
    pendingDay :: Day,
    pendingAgent :: AgentCheck
  }

-- The first path alone selects the history. The others only supply objects,
-- but each must still be available and complete.
sourceCoverage :: Bool -> Config -> Ledger -> String -> [FilePath] -> IO ([Pending], [HistoryIssue])
sourceCoverage includeMerges config ledger source paths = do
  done <- completedTokens ledger source
  issues <- mapM available paths
  (entries, failures) <- case zip paths issues of
    (primary, found) : _
      | MissingSource `notElem` found ->
        fromRight (Map.empty, [HistoryFailure]) <$> tryIOError (repository done primary)
    _ -> pure (Map.empty, [])
  pure ([Pending token day agent | (token, (day, agent)) <- Map.toList entries], concat issues ++ failures)
  where
    repository done primary = do
      dir <- gitDirectory primary
      selection <- selectBranch dir (selectedBranch config source)
      case selection of
        Left issue -> pure (Map.empty, [issue])
        Right tip -> do
          stores <- catMaybes <$> mapM (fmap (either (const Nothing) Just) . tryIOError . openStore) paths
          (complete, bytes) <- walk includeMerges config dir tip [store | store <- stores, clone store == primary] stores
          let (entries, malformed) = records config done (not complete) bytes
          pure (entries, [HistoryFailure | malformed])

available :: FilePath -> IO [HistoryIssue]
available path = fmap (fromRight [MissingSource]) $
  tryIOError $ do
    -- An explicit git directory also supports bare repositories and gitfiles,
    -- without searching an unavailable path's parents for a different repo.
    dir <- gitDirectory path
    (ok, shallow) <- git dir ["rev-parse", "--is-shallow-repository"]
    pure $ case shallow of
      _ | not ok -> [MissingSource]
      "false\n" -> []
      "true\n" -> [Shallow]
      _ -> [HistoryFailure]

-- Resolve the one ref that holds the configured branch to a commit ID. Only
-- a bare clone with a remote may use its local branch, where a plain bare
-- clone keeps the remote's branches. A worktree's may hold unpushed commits.
selectBranch :: FilePath -> String -> IO (Either HistoryIssue B.ByteString)
selectBranch dir branch = do
  remotes <- git dir ["remote"]
  bare <- git dir ["rev-parse", "--is-bare-repository"]
  case (remotes, bare) of
    ((True, ""), (True, _)) -> required <$> local
    ((True, _), (True, "false\n")) -> required <$> tracking
    ((True, _), (True, "true\n")) -> do
      found <- tracking
      if found == Right Nothing then required <$> local else pure (required found)
    _ -> pure (Left BranchFailure)
  where
    local = resolveRef dir "refs/heads/" branch
    tracking = resolveRef dir "refs/remotes/origin/" branch
    required = (>>= maybe (Left MissingBranch) Right)

-- Nothing means the ref is absent. A ref that exists but cannot be used is a
-- failure, so it never falls back to another one. When Git cannot read a loose
-- ref's directory, the listing silently shows an older packed value instead.
-- The exact lookup fails or differs there. It needs no object, so another clone
-- may still supply the commit.
resolveRef :: FilePath -> String -> String -> IO (Either HistoryIssue (Maybe B.ByteString))
resolveRef dir namespace branch = do
  (clean, bytes) <- git dir ["for-each-ref", "--format=%(objectname)%00%(symref)%00%(refname)", ref]
  -- The pattern also matches refs below this name.
  case [(oid, target) | [oid, target, name] <- map (B.split '\0') (B.lines bytes), name == encode ref] of
    [(oid, target)]
      | B.null target || B.isPrefixOf (encode namespace) target -> do
        exact <- git dir ["-c", "core.warnAmbiguousRefs=false", "rev-parse", "--verify", ref]
        pure (if exact == (True, oid <> "\n") then Right (Just oid) else Left BranchFailure)
    [] | clean -> do
      unreadable <- hidden
      pure (if unreadable then Left BranchFailure else Right Nothing)
    _ -> pure (Left BranchFailure)
  where
    ref = namespace ++ branch
    encode = encodeUtf8 . T.pack
    -- Git lists an unreadable loose ref or directory as if it were absent.
    hidden = do
      location <- checked (git dir ["rev-parse", "--git-path", ref])
      encoding <- getFileSystemEncoding
      path <- B.useAsCString (B.takeWhile (/= '\n') location) (peekCString encoding)
      status <- tryIOError (getSymbolicLinkStatus path)
      pure $ case status of
        Right found -> not (isDirectory found)
        Left err -> (Errno <$> ioe_errno err) `notElem` [Just eNOENT, Just eNOTDIR]

-- Walk from a fixed commit, so a ref that moves meanwhile changes nothing. The
-- refs and shallow boundary always come from the first clone. Start with its
-- objects, then retry from each other store in case one of them is damaged.
walk :: Bool -> Config -> FilePath -> B.ByteString -> [Store] -> [Store] -> IO (Bool, B.ByteString)
walk includeMerges config dir tip primary stores = attempt (primary ++ [s | s <- stores, clone s `notElem` map clone primary])
  where
    attempt [] = pure (False, "")
    attempt (current : rest) = do
      result <- list (sharing current stores)
      if fst result || null rest
        then pure result
        else do
          other <- attempt rest
          pure (if fst other then other else result)
    list environment = do
      let run args = runGit environment (("--git-dir=" ++ dir) : args)
      kind <- run ["cat-file", "-t", B.unpack tip]
      if kind /= (True, "commit\n")
        then pure (False, "")
        else
          run $
            ["log"] ++ ["--no-merges" | not includeMerges]
              ++ [ "--no-show-signature",
                   "--no-notes",
                   "--no-patch",
                   "--encoding=UTF-8",
                   "-z",
                   "--format=" ++ fields,
                   B.unpack tip,
                   "--"
                 ]
    inspect = coAuthors config || detectsAgents config
    fields = "%H%x00%at%x00%an%x00%ae%x00" ++ if inspect then "%B" else ""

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
