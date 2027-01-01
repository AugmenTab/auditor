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
    authorNames,
    authorEmails,
    coAuthors,
    agentEmails,
    excluded,
    languageOverride,
    modeOn,
  )
where

import Control.Applicative ((<|>))
import Control.Monad (foldM_, unless, when)
import Data.Aeson (FromJSON, Key, Object, Value, decodeStrict', withObject, (.!=), (.:), (.:!))
import Data.Aeson.Types (Parser, parseEither)
import qualified Data.ByteString as BS
import Data.Char (isAlphaNum, isAscii, isDigit, isSpace)
import Data.List (find, foldl', isPrefixOf, tails)
import qualified Data.Map.Strict as Map
import Data.Time (Day, defaultTimeLocale, parseTimeM)
import System.Directory (makeAbsolute)
import System.FilePath (joinPath, splitDirectories, takeDirectory, (</>))
import System.IO.Error (tryIOError)

data Mode = Independent | AIAssisted deriving (Eq, Ord, Show)

modeName :: Mode -> String
modeName Independent = "independent"
modeName AIAssisted = "ai-assisted"

-- Whether a commit's trailers were inspected for configured AI identities.
-- Unchecked covers legacy records and scans without configured addresses.
data AgentCheck = Unchecked | NoMatch | Matched deriving (Eq, Show)

data Range = Range {starts :: Day, ends :: Day, declaredMode :: Mode}

data Source = Source
  { sourceKey :: String,
    clonePaths :: [FilePath],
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
    fallbackMode :: Maybe Mode,
    exclusions :: [String],
    languages :: [(FilePath, String)]
  }

sourcePaths :: Config -> [(String, [FilePath])]
sourcePaths c = [(sourceKey s, clonePaths s) | s <- sources c]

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
      detected = if agent == Matched then Just AIAssisted else Nothing
  declaredMode <$> find match (modeRanges source)
    <|> defaultMode source
    <|> detected
    <|> fallbackMode c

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
  trailers <- setting obj "coAuthors" False
  agents <- setting obj "aiCoAuthorEmails" []
  fallback <- obj .:! "fallbackMode" >>= traverse parseMode
  when (null names && null emails) (fail "supply author names or emails")
  unless (all nonblank names) (fail "blank author name")
  unless (all validEmail emails) (fail "invalid author email")
  unless (all validEmail agents) (fail "invalid AI co-author email")
  when (any (`elem` emails) agents) (fail "AI co-author email overlaps author emails")
  ignored <- setting obj "exclusions" defaultExclusions
  unless (all component ignored) (fail "invalid exclusion component")
  rules <- setting obj "languages" [] >>= mapM parseLanguage
  let config = Config ledger repos names emails trailers agents fallback ignored rules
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
  paths <- obj .: "paths" >>= mapM (localPath base "source paths")
  when (null paths) (fail "source paths must be nonempty")
  fallback <- obj .:! "default" >>= traverse parseMode
  ranges <- setting obj "ranges" [] >>= mapM parseRange
  let conflict (Range a b x) (Range c d y) = x /= y && a <= d && c <= b
  when
    (or [any (conflict r) rest | r : rest <- tails ranges])
    (fail "conflicting overlapping source ranges")
  pure (Source key paths fallback ranges)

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
