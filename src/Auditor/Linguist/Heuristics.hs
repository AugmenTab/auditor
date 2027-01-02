{-# LANGUAGE OverloadedStrings #-}

-- | Content rules for file extensions that several Linguist languages share.
-- Adapted from Linguist's heuristics.yml at the catalog's pinned revision. See
-- NOTICE for provenance and license.
module Auditor.Linguist.Heuristics (Verdict (..), disambiguate) where

import qualified Data.ByteString.Char8 as B
import Data.Char (isAlpha, isAlphaNum, isAscii, isDigit, isUpper, toLower)
import Data.List (find)
import Data.Maybe (isJust, mapMaybe)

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
  [ (".cs", Rules [("Smalltalk", smalltalk), ("C#", cSharp)] Nothing),
    (".ex", Rules [("Elixir", elixir), ("Euphoria", euphoria)] Nothing),
    (".gd", Rules [("GAP", gap), ("GDScript", gdScript)] Nothing),
    (".h", Rules [("Objective-C", objectiveC), ("C++", cpp)] (Just "C")),
    (".html", Rules [("Ecmarkup", ecmarkup)] (Just "HTML")),
    (".json", Rules [("OASv2-json", jsonApi "\"swagger\":" '2'), ("OASv3-json", jsonApi "\"openapi\":" '3')] (Just "JSON")),
    (".md", Rules [("GCC Machine Description", machineDescription)] (Just "Markdown")),
    (".php", Rules [("Hack", B.isInfixOf "<?hh"), ("PHP", contains (leads (/= 'h')) "<?")] Nothing),
    (".pl", Rules [("Prolog", prolog), ("Perl", perl), ("Raku", raku)] Nothing),
    (".properties", Rules [("INI", ini), ("Java Properties", javaProperties)] Nothing),
    -- Rust itself is recognized earlier, from code outside comments and strings.
    (".rs", Rules [("RenderScript", renderScript), ("XML", anyIndented (B.isPrefixOf "<?xml"))] Nothing),
    (".sol", Rules [("Solidity", solidity), ("Gerber Image", gerber)] Nothing),
    (".sql", Rules [("PLpgSQL", plpgsql . lower), ("SQLPL", sqlpl . lower), ("PLSQL", plsql . lower), ("TSQL", tsql . lower)] (Just "SQL")),
    (".ts", Rules [("XML", contains wordEnd "<TS")] (Just "TypeScript")),
    (".tsx", Rules [("XML", anyIndented (phrase ["<?xml", "version"]) . lower)] (Just "TSX")),
    (".txt", Rules [("Adblock Filter List", adblock)] (Just "Text")),
    (".vim", Rules [("Vim9 Script", vim9)] (Just "Vim script")),
    (".yaml", yaml),
    (".yml", yaml)
  ]
  where
    yaml = Rules [("MiniYAML", miniYaml), ("OASv2-yaml", yamlApi "swagger:" '2'), ("OASv3-yaml", yamlApi "openapi:" '3')] (Just "YAML")

-- Character classes are ASCII only, as in the upstream patterns.
space, letterOrDigit, wordCharacter :: Char -> Bool
space c = c `elem` (" \t\n\r\f\v" :: String)
letterOrDigit c = isAscii c && isAlphaNum c
wordCharacter c = letterOrDigit c || c == '_'

lower :: B.ByteString -> B.ByteString
lower = B.map toLower

-- The source from the start of each line, so a pattern may run past its end.
lineStarts :: B.ByteString -> [B.ByteString]
lineStarts source = source : map (\i -> B.drop (i + 1) source) (B.elemIndices '\n' source)

anyLine, anyIndented :: (B.ByteString -> Bool) -> B.ByteString -> Bool
anyLine test = any test . lineStarts
anyIndented test = anyLine (test . B.dropWhile (\c -> space c && c /= '\n'))

firstLine :: B.ByteString -> B.ByteString
firstLine = B.takeWhile (/= '\n')

wordStart, wordEnd :: B.ByteString -> Bool
wordStart = any (wordCharacter . fst) . B.uncons
wordEnd = not . wordStart

leads :: (Char -> Bool) -> B.ByteString -> Bool
leads test = any (test . fst) . B.uncons

-- Every place where the text occurs, tested on what follows it.
contains :: (B.ByteString -> Bool) -> B.ByteString -> B.ByteString -> Bool
contains test text source = case B.breakSubstring text source of
  (_, found)
    | B.null found -> False
    | otherwise -> let rest = B.drop (B.length text) found in test rest || contains test text rest

-- The same, where the text also has to begin a word.
containsWord :: (B.ByteString -> Bool) -> B.ByteString -> B.ByteString -> Bool
containsWord test text source = case B.breakSubstring text source of
  (before, found)
    | B.null found -> False
    | otherwise ->
      let rest = B.drop (B.length text) found
          begins = not (any (wordCharacter . snd) (B.unsnoc before))
       in (begins && test rest) || containsWord test text (B.drop 1 found)

after :: B.ByteString -> (B.ByteString -> Bool) -> B.ByteString -> Bool
after prefix test = any test . B.stripPrefix prefix

-- At least one space, then the rest.
spaced :: (B.ByteString -> Bool) -> B.ByteString -> Bool
spaced test rest = any (space . fst) (B.uncons rest) && test (B.dropWhile space rest)

-- Words separated by any amount of space. The last one may continue.
phrase :: [B.ByteString] -> B.ByteString -> Bool
phrase ws source = case ws of
  [] -> True
  [word] -> B.isPrefixOf word source
  word : rest -> after word (spaced (phrase rest)) source

containsPhrase :: [B.ByteString] -> B.ByteString -> Bool
containsPhrase ws = case ws of
  [] -> const True
  [word] -> B.isInfixOf word
  word : rest -> contains (spaced (phrase rest)) word

optional :: Char -> B.ByteString -> B.ByteString
optional c source = case B.uncons source of
  Just (found, rest) | found == c -> rest
  _ -> source

-- An API description names its version right after the key. JSON needs the
-- whole value in quotes, and YAML may leave them out.
jsonApi, yamlApi :: B.ByteString -> Char -> B.ByteString -> Bool
jsonApi key major = contains (after "\"" (any (B.isPrefixOf "\"") . version major) . optionalSpace) key
yamlApi key major = contains (isJust . version major . optional '"' . optional '\'' . optionalSpace) key

optionalSpace :: B.ByteString -> B.ByteString
optionalSpace source = if any (space . fst) (B.uncons source) then B.drop 1 source else source

-- What follows a version such as 3.0.1, if there is one.
version :: Char -> B.ByteString -> Maybe B.ByteString
version major source = do
  (first, rest) <- B.uncons source
  (separator, digits) <- B.uncons rest
  let (number, end) = B.span (\c -> isDigit c || c == '.') digits
  if first == major && separator /= '\n' && not (B.null number) then Just end else Nothing

ecmarkup :: B.ByteString -> Bool
ecmarkup = contains known "<emu-"
  where
    known rest =
      let (name, end) = B.span (\c -> letterOrDigit c || c == '-') rest
       in name `elem` names && all (\(c, _) -> c == '>' || space c) (B.uncons end)
    names = B.words "alg annex biblio clause eqn example figure gann gmod gprose grammar intro not-ref note nt prodref production rhs table t xref"

machineDescription :: B.ByteString -> Bool
machineDescription source = not (B.isInfixOf "</" source || anyLine markdown source) && anyLine definition source
  where
    markdown = any (\(c, _) -> letterOrDigit c || c `B.elem` "-=#!*[|>") . B.uncons
    definition line = B.isPrefixOf ";;" line || B.isPrefixOf "(define_" line

miniYaml :: B.ByteString -> Bool
miniYaml source = not (B.isInfixOf "---" source) && anyLine (indented . firstLine) source
  where
    indented line = B.isPrefixOf "\t" line && B.elem ':' (B.drop 1 (B.dropWhile (\c -> space c || c == ':') line))

-- One bracketed header of product names, each with an optional version.
adblock :: B.ByteString -> Bool
adblock = after "[" products
  where
    products source = any (end . number) (mapMaybe (`B.stripPrefix` source) names)
    end source =
      let rest = optionalBlank source
       in B.isPrefixOf "]" source || after ";" (products . optionalBlank) rest
    number source = case B.uncons source of
      Just (c, rest) | blank c, not (B.null (B.takeWhile isDigit rest)) -> parts (B.dropWhile isDigit rest)
      _ -> source
    parts source = case B.stripPrefix "." source of
      Just rest | not (B.null (B.takeWhile isDigit rest)) -> parts (B.dropWhile isDigit rest)
      _ -> source
    blank c = c == ' ' || c == '\t'
    optionalBlank source = if any (blank . fst) (B.uncons source) then B.drop 1 source else source
    names = concat [suffixed ["Adblock", "AdBlock", "adblock", "adBlock"] ["Plus", "plus"], suffixed ["ublock", "uBlock"] ["Origin", "origin"], ["Adguard", "AdGuard", "adguard", "adGuard"]]
    suffixed bases extras = [B.concat [base, B.singleton gap, extra] | base <- bases, gap <- " \t", extra <- extras] ++ bases

-- Comments and sections tell these apart. A plain assignment suits both, and
-- Linguist then reports INI.
ini, javaProperties :: B.ByteString -> Bool
ini source = entry "#!;" '=' source && (anyLine (startsWithAny ";[") source || not (anyLine (startsWithAny "#!") source))
javaProperties source = (entry "#!;" '=' source && anyLine (startsWithAny "#!") source) || entry "#!" ':' source

-- A line that is no comment, with the separator somewhere after its start.
entry :: B.ByteString -> Char -> B.ByteString -> Bool
entry comment separator source =
  any (B.elem separator . B.drop 1) (find (any ((`B.notElem` comment) . fst) . B.uncons) (lineStarts source))

startsWithAny :: B.ByteString -> B.ByteString -> Bool
startsWithAny characters = any ((`B.elem` characters) . fst) . B.uncons

renderScript :: B.ByteString -> Bool
renderScript source =
  B.isInfixOf "#include" source || B.isInfixOf "__attribute__" source
    || any (`containsPhrase` source) [["#pragma", "rs"], ["#pragma", "version"]]

objectiveC :: B.ByteString -> Bool
objectiveC = anyIndented (\line -> any (\word -> after word wordEnd line) directives || after "#import" (spaced header) line)
  where
    header = any (\name -> B.isInfixOf ".h\"" name || B.isInfixOf ".h>" name) . fmap snd . B.uncons . firstLine
    directives = ["@interface", "@class", "@protocol", "@property", "@end", "@synchronised", "@selector", "@implementation"]

cpp :: B.ByteString -> Bool
cpp source =
  any (`B.isInfixOf` source) ["__has_cpp_attribute", "__cplusplus >"]
    || contains wordStart "std::" source
    || anyIndented test source
  where
    test line =
      any (`B.isPrefixOf` line) ["try", "constexpr"]
        || firstLine line `elem` ["private:", "public:", "protected:"]
        || after "template" (B.isPrefixOf "<" . B.dropWhile space) line
        || after "catch" (B.isPrefixOf "(" . B.dropWhile space) line
        || any (\word -> after word (spaced wordStart) line) ["class", "namespace"]
        || after "using" (spaced (after "namespace" (spaced wordStart))) line
        || after "#" (after "include <" standard . B.dropWhile space) line
    standard rest = let (name, end) = B.break (== '>') rest in name `elem` headers && not (B.null end)
    headers = B.words "cstdint string vector map list array bitset queue stack forward_list unordered_map unordered_set istream ostream iostream"

smalltalk, cSharp :: B.ByteString -> Bool
smalltalk = contains method "!"
  where
    method rest =
      let (name, end) = B.span (\c -> wordCharacter c || space c) rest
       in B.isSuffixOf "methodsFor" name && B.length name > B.length "methodsFor" && B.isPrefixOf ": " end
cSharp = anyIndented (\line -> B.isPrefixOf "//" line || after "using" (spaced import_) line || after "namespace" (named . B.dropWhile space) line)
  where
    import_ rest =
      let (name, end) = B.span (\c -> dotted c || space c) (B.drop 1 rest)
       in leads (\c -> isAscii c && isUpper c) rest && not (B.null name) && B.isPrefixOf ";" end
    named rest =
      let (name, end) = B.span dotted rest
       in not (B.null name) && leads (`elem` ("{;" :: String)) (B.dropWhile space end)
    dotted c = wordCharacter c || c == '.'

elixir, euphoria :: B.ByteString -> Bool
elixir = anyIndented (\line -> any (\word -> after word (leads space) line) ["@moduledoc", "cond", "import", "quote", "unless"] || after "def" definition line)
  where
    definition rest = any (\word -> after word (leads (\c -> c == '(' || space c)) rest) ["exception", "impl", "macro", "module", "protocol"]
euphoria = anyIndented (\line -> after "namespace" (leads space) line || scoped ["public"] ["include"] line || scoped ["public", "export", "global"] kinds line)
  where
    scoped scopes ws line = declares ws line || any (\scope -> after scope (spaced (declares ws)) line) scopes
    declares ws line = any (\word -> after word (leads space) line) ws
    kinds = B.words "atom constant enum function integer object procedure sequence type"

gap, gdScript :: B.ByteString -> Bool
gap source = any (`B.isInfixOf` source) ["Declare", "BindGlobal", "KeyDependentOperation"]
gdScript source = any (`B.isInfixOf` source) (B.words "extends var const enum func class signal tool yield assert onready")

prolog, perl, raku :: B.ByteString -> Bool
prolog = anyLine (clause . B.breakSubstring ":-" . firstLine)
  where
    clause (before, found) = not (B.null found || B.elem '#' before)
perl source = not (anyIndented (after "use" (spaced (after "v6" wordEnd))) source) && (containsWord (spaced pragma) "use" source || anyIndented statement source || any (call . (`B.drop` source) . (+ 1)) (B.findIndices (\c -> space c || c == '$') source))
  where
    pragma rest = after "strict" wordEnd rest || after "5" wordEnd (optional 'v' rest)
    statement line =
      after "use" (spaced (\rest -> any (\word -> after word wordEnd rest) ["constant", "overload"])) line
        || any (\sigil -> after sigil export line) ["*", "@"]
        || after "our" (after "@" export . B.dropWhile space) line
        || after "package" (spaced package) line
    export = after "EXPORT" (B.isPrefixOf "=" . B.dropWhile space)
    package rest = any (\end -> leads (`elem` (";{" :: String)) (B.dropWhile space end) || spaced (leads isDigit . optional 'v') end) (qualified "::" rest)
    call rest = any (after "->" (leads (\c -> isAscii c && isAlpha c || c `elem` ("_[({" :: String)))) (qualified ":" rest)
    -- What follows a name and its further parts.
    qualified separator rest = if leads (\c -> wordCharacter c && not (isDigit c)) rest then Just (parts separator (B.dropWhile wordCharacter rest)) else Nothing
    parts separator rest = case B.stripPrefix separator rest of
      Just part | wordStart part -> parts separator (B.dropWhile wordCharacter part)
      _ -> rest
raku = anyIndented (\line -> after "use" (spaced (after "v6" wordEnd)) line || after "module" wordEnd line || after "class" wordEnd line || after "my" (spaced (after "class" wordEnd)) line)

solidity, gerber :: B.ByteString -> Bool
solidity source = containsWord (spaced (after "solidity" wordEnd)) "pragma" source || containsWord (spaced contract) "contract" source
  where
    contract rest =
      let end = B.dropWhile identifier rest
       in leads (\c -> identifier c && not (isDigit c)) rest && (opens end || spaced (after "is" (spaced parents)) end)
    parents rest = B.isPrefixOf "{" rest || leads identifier rest && B.elem '{' rest
    opens = B.isPrefixOf "{" . B.dropWhile space
    identifier c = wordCharacter c || c == '$'
gerber = anyLine command
  where
    command line =
      let (digits, end) = B.splitAt 2 (B.drop 1 line)
       in leads (`elem` ("DGMT" :: String)) line && B.length digits == 2 && B.all isDigit digits && after "*" (leads (`elem` ("\r\n" :: String))) end

vim9 :: B.ByteString -> Bool
vim9 = anyIndented (after "vim9script" (\rest -> ended rest || spaced (after "noclear" ended) rest))
  where
    ended rest = let (gone, end) = B.span space rest in B.null end || B.elem '\n' gone

-- SQL dialect markers, on lower-case source.
plpgsql, sqlpl, plsql, tsql :: B.ByteString -> Bool
plpgsql source =
  anyLine (after "\\i" wordEnd) source
    || anyIndented (phrase ["do", "$"]) source
    || any (`containsPhrase` source) [["language", "plpgsql"], ["language", "'plpgsql"]]
    || contains (\rest -> semicolon rest || spaced (after "work" semicolon) rest) "begin" source
  where
    semicolon = B.isPrefixOf ";" . B.dropWhile space
sqlpl source =
  any (`containsPhrase` source) [["alter", "module"], ["mode", "db2sql"], ["associate", "result", "set"]]
    || any (\name -> containsWord (const True) name source) ["syscat.", "sysproc."]
    || containsWord (B.all space . firstLine) "end!" source
plsql source =
  any (`B.isInfixOf` source) ["$$plsql_", "xmltype", "systimestamp", ".nextval"]
    || any (`containsPhrase` source) [["connect", "by"], ["authid", "definer"], ["authid", "current_user"]]
    || contains (\rest -> wordEnd rest && B.isPrefixOf "function" (B.dropWhile (not . wordCharacter) rest)) "constructor" source
tsql source =
  anyIndented (after "go" wordEnd) source
    || any (`containsPhrase` source) [["begin", "try"], ["begin", "catch"], ["output", "inserted"], ["declare", "@"]]
    || B.isInfixOf "[dbo]" source
