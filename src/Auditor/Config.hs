{-# LANGUAGE OverloadedStrings #-}

module Auditor.Config
  ( Config,
    Mode (..),
    modeName,
    parseMode,
    AgentCheck (..),
    validEmail,
    loadConfig,
    ledgerPath,
    sourcePaths,
    selectedBranch,
    authorNames,
    authorEmails,
    coAuthors,
    agentEmails,
    agentAddresses,
    detectsAgents,
    recognize,
    excluded,
    languageOverride,
    modeOn,
  )
where

import Auditor.Assistance (Assistance, Service (..), describe, publicLabel)
import Control.Applicative ((<|>))
import Control.Monad (foldM_, unless, when)
import Data.Aeson (FromJSON, Key, Object, Value, decodeStrict', withObject, (.!=), (.:), (.:!))
import Data.Aeson.Types (Parser, parseEither)
import qualified Data.ByteString as BS
import Data.Char (isAlphaNum, isAscii, isControl, isDigit, isHexDigit, isSpace, toLower)
import Data.List (find, foldl', isInfixOf, isPrefixOf, isSuffixOf, nub, tails)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Data.Time (Day, defaultTimeLocale, parseTimeM)
import System.Directory (makeAbsolute)
import System.FilePath (joinPath, splitDirectories, takeDirectory, (</>))
import System.IO.Error (tryIOError)

data Mode = Independent | AIAssisted deriving (Eq, Ord, Show)

modeName :: Mode -> String
modeName Independent = "independent"
modeName AIAssisted = "ai-assisted"

-- Whether a commit's trailers were inspected for configured AI identities.
-- Unchecked covers legacy records and scans without configured identities. A
-- match without assistance came from an address that has no known service.
data AgentCheck = Unchecked | NoMatch | Matched (Set.Set Assistance) deriving (Eq, Show)

data Range = Range {starts :: Day, ends :: Day, declaredMode :: Mode}

data Source = Source
  { sourceKey :: String,
    clonePaths :: [FilePath],
    sourceBranch :: String,
    defaultMode :: Maybe Mode,
    modeRanges :: [Range]
  }

data Config = Config
  { ledgerPath :: FilePath,
    sources :: [Source],
    authorNames :: [String],
    authorEmails :: [String],
    coAuthors :: Bool,
    agentEmails :: [String],
    services :: [Service],
    fallbackMode :: Maybe Mode,
    exclusions :: [String],
    languages :: [(FilePath, String)]
  }

sourcePaths :: Config -> [(String, [FilePath])]
sourcePaths c = [(sourceKey s, clonePaths s) | s <- sources c]

-- The single branch whose history a source counts.
selectedBranch :: Config -> String -> String
selectedBranch c key = maybe defaultBranch sourceBranch (find ((== key) . sourceKey) (sources c))

defaultBranch :: String
defaultBranch = "main"

excluded :: Config -> FilePath -> Bool
excluded c = any (`elem` exclusions c) . splitDirectories

languageOverride :: Config -> FilePath -> Maybe String
languageOverride c path = lookup path (languages c)

-- Explicit declarations win over retained trailer evidence, which wins over
-- the global fallback.
modeOn :: Config -> String -> AgentCheck -> Day -> Maybe Mode
modeOn c key agent day = do
  source <- find ((== key) . sourceKey) (sources c)
  let match range = starts range <= day && day <= ends range
      detected = case agent of
        Matched _ -> Just AIAssisted
        _ -> Nothing
  declaredMode <$> find match (modeRanges source)
    <|> defaultMode source
    <|> detected
    <|> fallbackMode c

-- Every address that identifies an AI agent, with or without a service.
agentAddresses :: Config -> [String]
agentAddresses c = agentEmails c ++ concatMap serviceEmails (services c)

detectsAgents :: Config -> Bool
detectsAgents c = not (null (agentEmails c) && null (services c))

-- Identify one credit from its display name and address. An address decides
-- alone, so a familiar name cannot vouch for an unlisted one. The inner
-- Nothing is a configured address without a service.
recognize :: Config -> String -> Maybe String -> Maybe (Maybe Assistance)
recognize c name (Just email) = case find (elem email . serviceEmails) (services c) of
  Just service -> Just (Just (describe service name))
  Nothing | email `elem` agentEmails c -> Just Nothing
  Nothing -> Nothing
recognize c value Nothing = case find (elem value . serviceNames) (services c) of
  Just service -> Just (Just (describe service value))
  Nothing -> recognize c "" (Just value)

loadConfig :: FilePath -> IO (Either String Config)
loadConfig file = do
  result <- tryIOError $ do
    absolute <- makeAbsolute file
    bytes <- BS.readFile absolute
    pure (takeDirectory absolute, decodeStrict' bytes)
  pure $ case result of
    Left _ -> Left "Configuration file cannot be read"
    Right (_, Nothing) -> Left "Configuration file contains invalid JSON"
    Right (base, Just value) -> case parseEither (parseConfig base) value of
      Left err -> Left ("Configuration: " ++ take 240 err)
      Right config -> Right config

-- Unlike .:?, .:! rejects explicit null for non-nullable settings.
setting :: FromJSON a => Object -> Key -> a -> Parser a
setting obj key fallback = obj .:! key .!= fallback

parseConfig :: FilePath -> Value -> Parser Config
parseConfig base = withObject "configuration" $ \obj -> do
  ledger <- obj .: "ledger" >>= localPath base "ledger"
  repos <- obj .: "sources" >>= mapM (parseSource base)
  names <- setting obj "names" []
  emails <- setting obj "emails" []
  historical <- setting obj "authorAddressAliases" []
  trailers <- setting obj "coAuthors" False
  agents <- setting obj "aiCoAuthorEmails" []
  assistants <- setting obj "aiServices" [] >>= mapM parseService
  fallback <- obj .:! "fallbackMode" >>= traverse parseMode
  when (null names && null emails && null historical) (fail "supply author names or emails")
  unless (all nonblank names) (fail "blank author name")
  unless (all validEmail emails) (fail "invalid author email")
  unless (all literal historical) (fail "invalid author address alias")
  unless (all validEmail agents) (fail "invalid AI co-author email")
  when (any (`elem` emails) agents) (fail "AI co-author email overlaps author emails")
  let owners = [(identity, serviceLabel s) | s <- assistants, identity <- serviceEmails s ++ serviceNames s]
      personal = names ++ emails ++ historical
  when (any (`elem` personal) (agents ++ map fst owners)) (fail "AI identity overlaps author identity")
  when (Set.size (Set.fromList (map (map toLower . serviceLabel) assistants)) /= length assistants) (fail "duplicate AI service")
  -- A service's own label cannot name a different service.
  consistent "ambiguous AI service identity" (owners ++ [(serviceLabel s, serviceLabel s) | s <- assistants])
  ignored <- setting obj "exclusions" defaultExclusions
  unless (all component ignored) (fail "invalid exclusion component")
  rules <- setting obj "languages" [] >>= mapM parseLanguage
  let config = Config ledger repos names (emails ++ historical) trailers agents assistants fallback ignored rules
      aliases = sourcePaths config
  when (Map.size (Map.fromList aliases) /= length aliases) (fail "duplicate source id")
  consistent "ambiguous clone path" [(path, key) | (key, paths) <- aliases, path <- paths]
  consistent "conflicting language assignments" rules
  pure config

consistent :: (Ord k, Eq v) => String -> [(k, v)] -> Parser ()
consistent message entries = do
  let insert seen (key, value) = case Map.lookup key seen of
        Just old | old /= value -> fail message
        _ -> pure (Map.insert key value seen)
  foldM_ insert Map.empty entries

nonblank :: String -> Bool
nonblank s = not (all isSpace s) && '\0' `notElem` s

-- Text that can occupy a Git identity field, matched exactly as written.
literal :: String -> Bool
literal s = nonblank s && not (any (\c -> isControl c || c `elem` ("<>" :: String)) s)

validEmail :: String -> Bool
validEmail email = case break (== '@') email of
  (user, '@' : domain) ->
    length email <= 254 && length user <= 64
      && dotted (all (\c -> asciiWord c || c `elem` ("!#$%&'*+-/=?^_`{|}~" :: String))) user
      && dotted label domain
  _ -> False
  where
    asciiWord c = isAscii c && isAlphaNum c
    label s =
      length s <= 63 && head s /= '-' && last s /= '-'
        && all (\c -> asciiWord c || c == '-') s
    dotted valid s = case break (== '.') s of
      ([], _) -> False
      (part, []) -> valid part
      (part, _ : rest) -> valid part && dotted valid rest

-- Resolve lexically so even a missing clone has stable path ownership.
localPath :: FilePath -> String -> FilePath -> Parser FilePath
localPath base field path = do
  unless (nonblank path && local path) (fail (field ++ " requires a local path"))
  let step stack ".." = drop 1 stack
      step stack "." = stack
      step stack "/" = stack
      step stack part = part : stack
  pure $ "/" </> joinPath (reverse (foldl' step [] (splitDirectories (base </> path))))

local :: FilePath -> Bool
local path =
  ':' `notElem` takeWhile (/= '/') path
    && not ("//" `isPrefixOf` path || "\\\\" `isPrefixOf` path)

-- A literal short branch name under Git's own naming rules. Anything Git could
-- read as another ref, an option or a revision is rejected.
validBranch :: String -> Bool
validBranch name =
  all part (splitOn '/' name)
    && not (any (`isPrefixOf` name) ("-" : map (++ "/") ["refs", "heads", "tags", "remotes", "origin"]))
    && not (any (`isInfixOf` name) ["..", "@{"])
    && not (any (\c -> isSpace c || isControl c || c `elem` ("~^:?*[\\" :: String)) name)
    && not ("." `isSuffixOf` name || name `elem` ["@", "HEAD"] || "_HEAD" `isSuffixOf` name)
    && not (length name `elem` [40, 64] && all isHexDigit name)
  where
    part s = not (null s || "." `isPrefixOf` s || ".lock" `isSuffixOf` s)
    splitOn c s = case break (== c) s of
      (first, _ : rest) -> first : splitOn c rest
      (first, []) -> [first]

defaultExclusions :: [String]
defaultExclusions =
  [ "generated",
    "build",
    "dist",
    "dist-newstyle",
    "target",
    "vendor",
    "node_modules",
    "package-lock.json",
    "yarn.lock",
    "pnpm-lock.yaml",
    "Cargo.lock",
    "poetry.lock"
  ]

component :: String -> Bool
component s = nonblank s && s /= "." && s /= ".." && '/' `notElem` s && '\\' `notElem` s

parseLanguage :: Value -> Parser (FilePath, String)
parseLanguage = withObject "languages rule" $ \obj -> do
  path <- obj .: "path"
  language <- obj .: "language"
  let parts = splitDirectories path
  unless
    (local path && all component parts && joinPath parts == path && nonblank path)
    (fail "invalid repository-relative language path")
  unless (nonblank language) (fail "blank language")
  pure (path, language)

parseSource :: FilePath -> Value -> Parser Source
parseSource base = withObject "source" $ \obj -> do
  key <- obj .: "id"
  unless (nonblank key) (fail "blank source id")
  paths <- nub <$> (obj .: "paths" >>= mapM (localPath base "source paths"))
  when (null paths) (fail "source paths must be nonempty")
  branch <- setting obj "branch" defaultBranch
  unless (validBranch branch) (fail "invalid source branch (use a short name such as main or release/stable)")
  fallback <- obj .:! "default" >>= traverse parseMode
  ranges <- setting obj "ranges" [] >>= mapM parseRange
  let conflict (Range a b x) (Range c d y) = x /= y && a <= d && c <= b
  when
    (or [any (conflict r) rest | r : rest <- tails ranges])
    (fail "conflicting overlapping source ranges")
  pure (Source key paths branch fallback ranges)

parseService :: Value -> Parser Service
parseService = withObject "AI service" $ \obj -> do
  service <- Service <$> obj .: "service" <*> setting obj "emails" [] <*> setting obj "names" [] <*> setting obj "models" []
  unless (all publicLabel (serviceLabel service : serviceModels service)) (fail "invalid AI service or model label")
  unless (all validEmail (serviceEmails service)) (fail "invalid AI service email")
  unless (all name (serviceNames service)) (fail "invalid AI service name")
  when (null (serviceEmails service) && null (serviceNames service)) (fail "AI service needs an email or name")
  pure service
  where
    -- Trailer values arrive trimmed, and addresses belong under emails.
    name s = literal s && '@' `notElem` s && not (isSpace (head s) || isSpace (last s))

parseMode :: MonadFail m => String -> m Mode
parseMode "independent" = pure Independent
parseMode "ai-assisted" = pure AIAssisted
parseMode _ = fail "unsupported authorship mode"

parseRange :: Value -> Parser Range
parseRange = withObject "range" $ \obj -> do
  start <- obj .: "from" >>= date
  end <- obj .: "to" >>= date
  when (start > end) (fail "range ends before start")
  mode <- obj .: "mode" >>= parseMode
  pure (Range start end mode)
  where
    date s = case parseTimeM False defaultTimeLocale "%F" s of
      Just day | map (\c -> if isDigit c then '0' else c) s == "0000-00-00" -> pure day
      _ -> fail "invalid range date (expected YYYY-MM-DD)"
