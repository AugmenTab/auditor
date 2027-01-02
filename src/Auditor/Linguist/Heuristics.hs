{-# LANGUAGE OverloadedStrings #-}

-- | Content rules for file extensions that several Linguist languages share.
-- Adapted from Linguist's heuristics.yml at the catalog's pinned revision. See
-- NOTICE for provenance and license.
module Auditor.Linguist.Heuristics (Verdict (..), disambiguate) where

import qualified Data.ByteString.Char8 as B
import Data.Char (isAlphaNum, isDigit, isSpace, toLower)

data Verdict
  = -- | The content identifies the language.
    Evidence String
  | -- | Nothing in the content points elsewhere, so the usual language applies.
    Default String
  deriving (Eq, Show)

data Rules = Rules [(String, B.ByteString -> Bool)] (Maybe String)

-- | The first matching rule decides. Like Linguist, read at most 50 KiB.
disambiguate :: String -> B.ByteString -> Maybe Verdict
disambiguate suffix body = do
  Rules tests usual <- lookup suffix table
  let source = B.take 51200 body
  case filter (\(_, test) -> test source) tests of
    (language, _) : _ -> Just (Evidence language)
    [] -> fmap Default usual

table :: [(String, Rules)]
table =
  [ (".h", Rules [("Objective-C", objectiveC), ("C++", cpp)] (Just "C")),
    (".html", Rules [("Ecmarkup", ecmarkup)] (Just "HTML")),
    (".json", Rules [("OASv2-json", api "\"swagger\":" '2'), ("OASv3-json", api "\"openapi\":" '3')] (Just "JSON")),
    (".md", Rules [("GCC Machine Description", machineDescription)] (Just "Markdown")),
    (".properties", Rules [("INI", ini), ("Java Properties", javaProperties)] Nothing),
    (".rs", Rules [("RenderScript", renderScript), ("XML", anyLine (B.isPrefixOf "<?xml" . B.dropSpace))] Nothing),
    (".sql", Rules sql (Just "SQL")),
    (".ts", Rules [("XML", contains wordEnd "<TS")] (Just "TypeScript")),
    (".tsx", Rules [("XML", anyLine (B.isPrefixOf "<?xml version" . lower . B.dropSpace))] (Just "TSX")),
    (".txt", Rules [("Adblock Filter List", adblock)] (Just "Text")),
    (".yaml", yaml),
    (".yml", yaml)
  ]
  where
    yaml = Rules [("MiniYAML", miniYaml), ("OASv2-yaml", api "swagger:" '2'), ("OASv3-yaml", api "openapi:" '3')] (Just "YAML")

anyLine :: (B.ByteString -> Bool) -> B.ByteString -> Bool
anyLine test = any test . B.lines

lower :: B.ByteString -> B.ByteString
lower = B.map toLower

wordCharacter :: Char -> Bool
wordCharacter c = isAlphaNum c || c == '_'

wordEnd :: B.ByteString -> Bool
wordEnd rest = not (any (wordCharacter . fst) (B.uncons rest))

-- Every place where the text occurs, tested on what follows it.
contains :: (B.ByteString -> Bool) -> B.ByteString -> B.ByteString -> Bool
contains test text source = case B.breakSubstring text source of
  (_, found)
    | B.null found -> False
    | otherwise -> let rest = B.drop (B.length text) found in test rest || contains test text rest

startsWord :: B.ByteString -> B.ByteString -> Bool
startsWord word line = maybe False wordEnd (B.stripPrefix word line)

-- An API description names its major version right after the key.
api :: B.ByteString -> Char -> B.ByteString -> Bool
api key major = contains version key
  where
    version rest =
      let value = B.dropWhile (`B.elem` "'\"") (if B.null (B.takeWhile isSpace (B.take 1 rest)) then rest else B.drop 1 rest)
       in case B.unpack (B.take 3 value) of
            [first, _, next] -> first == major && (isDigit next || next == '.')
            _ -> False

ecmarkup :: B.ByteString -> Bool
ecmarkup = contains known "<emu-"
  where
    known rest =
      let (name, after) = B.span (\c -> isAlphaNum c || c == '-') rest
       in name `elem` names && (B.null after || B.head after == '>' || isSpace (B.head after))
    names = B.words "alg annex biblio clause eqn example figure gann gmod gprose grammar intro not-ref note nt prodref production rhs table t xref"

machineDescription :: B.ByteString -> Bool
machineDescription source = not (B.isInfixOf "</" source || anyLine markdown source) && anyLine definition source
  where
    markdown line = any (\(c, _) -> isAlphaNum c || c `B.elem` "-=#!*[|>") (B.uncons line)
    definition line = B.isPrefixOf ";;" line || B.isPrefixOf "(define_" line

miniYaml :: B.ByteString -> Bool
miniYaml source = not (B.isInfixOf "---" source) && anyLine indented source
  where
    indented line =
      let rest = B.dropWhile (== '\t') line
       in B.isPrefixOf "\t" line && B.elem ':' (B.drop 1 (B.dropWhile (\c -> isSpace c || c == ':') rest))

adblock :: B.ByteString -> Bool
adblock source = any (`B.isPrefixOf` lower source) ["[adblock", "[ublock", "[adguard"]

-- Comments and sections tell these apart. A plain assignment suits both, and
-- Linguist then reports INI.
ini, javaProperties :: B.ByteString -> Bool
ini source = anyLine assignment source && (anyLine (startsWithAny ";[") source || not (anyLine (startsWithAny "#!") source))
javaProperties source = (anyLine assignment source && anyLine (startsWithAny "#!") source) || anyLine pair source
  where
    pair line = not (startsWithAny "#!" line) && B.elem ':' line

assignment :: B.ByteString -> Bool
assignment line = not (startsWithAny "#!;=" line) && B.elem '=' line

startsWithAny :: B.ByteString -> B.ByteString -> Bool
startsWithAny characters line = any ((`B.elem` characters) . fst) (B.uncons line)

-- Rust itself is recognized earlier, from code outside comments and strings.
renderScript :: B.ByteString -> Bool
renderScript source = B.isInfixOf "#include" source || B.isInfixOf "__attribute__" source || contains pragma "#pragma" source
  where
    pragma rest = any (`B.isPrefixOf` B.dropSpace rest) ["rs", "version"]

objectiveC :: B.ByteString -> Bool
objectiveC = anyLine (test . B.dropSpace)
  where
    test line = any (`startsWord` line) directives || (B.isPrefixOf "#import" line && any (`B.isInfixOf` line) [".h\"", ".h>"])
    directives = ["@interface", "@class", "@protocol", "@property", "@end", "@synchronised", "@selector", "@implementation"]

cpp :: B.ByteString -> Bool
cpp source = B.isInfixOf "__has_cpp_attribute" source || B.isInfixOf "__cplusplus >" source || contains (not . wordEnd) "std::" source || anyLine (test . B.dropSpace) source
  where
    test line =
      any (`B.isPrefixOf` line) ["try", "constexpr"]
        || any (`elem` ["private:", "public:", "protected:"]) [B.dropWhileEnd (== '\r') line]
        || maybe False (B.isPrefixOf "<" . B.dropSpace) (B.stripPrefix "template" line)
        || maybe False (B.isPrefixOf "(" . B.dropSpace) (B.stripPrefix "catch" line)
        || declaration (B.words line)
        || standardHeader line
    declaration ws = case ws of
      "using" : "namespace" : name : _ -> named name
      keyword : name : _ -> keyword `elem` ["class", "namespace"] && named name
      _ -> False
    named = not . wordEnd
    standardHeader line = case B.stripPrefix "#" line >>= B.stripPrefix "include <" . B.dropSpace of
      Just rest -> B.takeWhile (/= '>') rest `elem` headers
      Nothing -> False
    headers = B.words "cstdint string vector map list array bitset queue stack forward_list unordered_map unordered_set iostream ostream istream"

-- Dialect markers, compared in lower case with single spaces.
sql :: [(String, B.ByteString -> Bool)]
sql =
  [ ("PLpgSQL", dialect ["language plpgsql", "language 'plpgsql", "begin;", "begin ;", "begin work;", "begin work ;"] (\line -> startsWord "\\i" line || B.isPrefixOf "do $" line)),
    ("SQLPL", dialect ["alter module", "mode db2sql", " syscat.", " sysproc.", "associate result set"] (B.isSuffixOf " end!" . B.append " ")),
    ("PLSQL", dialect ["$$plsql_", "xmltype", "systimestamp", ".nextval", "connect by", "authid definer", "authid current_user", "constructor function"] (const False)),
    ("TSQL", dialect ["begin try", "begin catch", "output inserted", "declare @", "[dbo]"] (startsWord "go"))
  ]
  where
    dialect phrases test source =
      let flat = B.append " " (B.unwords (B.words (lower source)))
       in any (`B.isInfixOf` flat) phrases || anyLine (test . B.unwords . B.words . lower) source
