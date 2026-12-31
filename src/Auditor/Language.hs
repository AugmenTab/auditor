module Auditor.Language (Observation(..), Method(..), methodName, black, classifyChanges, catalogRevision, ruleVersion) where

import Auditor.Changes (Change(..))
import Auditor.Config (Config, excluded, languageOverride)
import Auditor.Linguist.Catalog (catalog, catalogRevision)
import qualified Data.ByteString.Char8 as B
import Data.Char (isAlpha, isSpace, toLower)
import Data.Int (Int64)
import Data.List (intersect, isPrefixOf, nub, stripPrefix, tails)
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe, listToMaybe, mapMaybe)
import qualified Data.Text as T
import Data.Text.Encoding (decodeUtf8', decodeUtf8With)
import Data.Text.Encoding.Error (lenientDecode)
import System.FilePath (takeFileName)

ruleVersion :: String
ruleVersion = "auditor-2/" ++ catalogRevision

-- Local additions stay independent of the generated Linguist catalog.
black :: (String, String, String)
black = ("Black", ".blk", "#000000")

data Method = Filename | Extension | Shebang | Modeline | Syntax | Override | Unclassified
  deriving (Eq, Ord, Show)

methodName :: Method -> String
methodName = map toLower . show

data Observation = Observation
  { observedLanguage :: Maybe String
  , addedLines :: Int64
  , removedLines :: Int64
  , method :: Method
  } deriving (Eq, Ord, Show)

classifyChanges :: Config -> [Change] -> Either String [Observation]
classifyChanges config = fmap concat . traverse classify
  where
    classify (Change _ _ Nothing _ _ _ _) = Right []
    classify (Change old new (Just (a,d)) before after _ _) =
      (++) <$> side new after a 0 <*> side old before 0 d
    side _ _ 0 0 = Right []
    side Nothing _ _ _ = Left "Missing historical path"
    side (Just raw) content a d
      | any (excluded config) (mapMaybe decodePath (B.split '/' raw)) = Right []
      | otherwise = case content of
          Nothing -> Left "Missing historical blob"
          Just body -> Right [case decodePath raw >>= languageOverride config of
            Just lang -> observation (Just lang) Override
            Nothing -> case detect (takeFileName path) body of
              Just (lang,origin) -> observation (Just lang) origin
              Nothing -> observation Nothing Unclassified]
      where
        observation lang = Observation lang (fromIntegral a) (fromIntegral d)
        -- Only catalog detection tolerates malformed bytes. Configuration
        -- requires exact UTF-8 matches, independently for each exclusion.
        decodePath = either (const Nothing) (Just . T.unpack) . decodeUtf8'
        path = T.unpack (decodeUtf8With lenientDecode raw)

type Index = Map.Map String [String]

filenames, extensions, modes, interpreters :: Index
filenames = index [(f,l) | (l,fs,_,_,_) <- catalog, f <- fs]
extensions = index $ (suffix,name) : [(e,l) | (l,_,es,_,_) <- catalog, e <- es]
  where (name,suffix,_) = black
modes = index [(map toLower m,l) | (l,_,_,ms,_) <- catalog, m <- l:ms]
interpreters = index [(i,l) | (l,_,_,_,is) <- catalog, i <- is]

index :: [(String,String)] -> Index
index pairs = Map.fromListWith (++) [(k,[l]) | (k,l) <- pairs]

unique :: [String] -> Maybe String
unique xs = case nub xs of
  [x] -> Just x
  _ -> Nothing

-- Prefer a literal filename, then the longest known compound suffix.
detect :: String -> B.ByteString -> Maybe (String,Method)
detect name body = case hints of
  [] -> Nothing
  (initial,origin):rest -> do
    -- Retain ambiguous hints as constraints. Credit the hint that first
    -- narrows the intersection to one language, then check later conflicts.
    let narrow (possible,previous) (options,current) =
          (possible `intersect` options, if length possible == 1 then previous else current)
        (remaining,chosen) = foldl narrow (nub initial,origin) rest
    lang <- unique remaining
    pure (lang,chosen)
  where
    suffixes = filter (isPrefixOf ".") (tails name)
    (pathMethod,candidates) = case Map.lookup name filenames of
      Just ls -> (Filename,ls)
      Nothing -> (Extension,fromMaybe [] (listToMaybe (mapMaybe (`Map.lookup` extensions) suffixes)))
    source = B.unpack body
    lsBody = B.lines body
    edges = map B.unpack (take 5 lsBody ++ take 5 (reverse lsBody))
    hints = [(candidates,pathMethod) | not (null candidates)] ++
            [(l,Shebang) | Just l <- [listToMaybe lsBody >>= shebang . B.unpack]] ++
            [(l,Modeline) | line <- edges, l <- modelines line] ++
            [([l],m) | (l,m) <- syntax candidates source]

shebang :: String -> Maybe [String]
shebang line = do
  command <- stripPrefix "#!" line
  (exe:args) <- pure (words command)
  program <- case takeFileName exe of
    "env" -> listToMaybe (dropWhile (\a -> "-" `isPrefixOf` a || '=' `elem` a) args)
    other -> Just other
  Map.lookup program interpreters

modelines :: String -> [[String]]
modelines raw = mapMaybe (`Map.lookup` modes) (emacs ++ vim)
  where
    line = map toLower raw
    parts = T.splitOn (T.pack "-*-") (T.pack line)
    emacs = fields parts
    fields (_:body:rest@(_:_)) =
      concatMap (mode . words . T.unpack) (T.splitOn (T.pack ";") body) ++ fields rest
    fields _ = []
    mode [m] = [maybe m id (stripPrefix "mode:" m)]
    mode ["mode:",m] = [m]
    mode _ = []
    vim = [m | (c:rest) <- tails (' ':line), isSpace c, marker <- ["vim:","vi:","ex:"],
           Just options <- [stripPrefix marker rest],
           option <- words (map (\c -> if c == ':' then ' ' else c) options),
           key <- ["ft=","filetype=","syntax="], Just m <- [stripPrefix key option]]

syntax :: [String] -> String -> [(String,Method)]
syntax candidates source
  | "Mercury" `elem` candidates && "Objective-C" `elem` candidates =
      [("Mercury",Syntax) | any mercury code] ++ [("Objective-C",Syntax) | any objc code]
  -- Validate the .rs extension against a function declaration because
  -- Linguist also lists RenderScript and XML for this suffix.
  | "Rust" `elem` candidates && length candidates > 1 = [("Rust",Extension) | any rust code]
  | otherwise = []
  where
    code = map (dropWhile isSpace) (lines (active source))
    mercury line = case stripPrefix ":-" line of
      Just rest -> case words rest of
        "module":name:_ -> identifier name && last name == '.'
        [decl] -> decl `elem` ["interface.","implementation."]
        _ -> False
      Nothing -> False
    objc line = case words line of
      keyword:name:_ -> keyword `elem` ["@interface","@implementation","@protocol"] && identifier name
      _ -> False
    rust line = case words line of
      "fn":name:_ -> identifier name && '(' `elem` line
      _ -> False
    identifier (c:_) = isAlpha c || c == '_'
    identifier [] = False

-- Strip comments only for syntax evidence. Keep line boundaries and mask
-- quoted literals so embedded delimiters cannot open or close comments.
active :: String -> String
active [] = []
active ('/':'*':xs) = ' ' : block '*' xs
active ('%':'{':xs) = ' ' : block '%' xs
active ('/':'/':xs) = active (dropWhile (/= '\n') xs)
active ('%':xs) = active (dropWhile (/= '\n') xs)
active (q:xs) | q `elem` "\"'" = q : quoted q xs
active (x:xs) = x : active xs

block :: Char -> String -> String
block _ [] = []
block '*' ('*':'/':xs) = ' ' : active xs
block '%' ('%':'}':xs) = ' ' : active xs
block kind ('\n':xs) = '\n' : block kind xs
block kind (_:xs) = block kind xs

quoted :: Char -> String -> String
quoted _ [] = []
quoted q ('\\':_:xs) = quoted q xs
quoted q (x:xs) | x == q = active xs
                | otherwise = quoted q xs
