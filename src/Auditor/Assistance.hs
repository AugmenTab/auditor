-- Public service, model and version labels derived from configured AI
-- identities. Nothing else from a trailer leaves this module.
module Auditor.Assistance (Assistance (..), Service (..), publicLabel, describe) where

import Data.Char (isAlphaNum, isAscii, isDigit)
import Data.List (isPrefixOf, isSuffixOf, sortOn, stripPrefix)
import Data.Maybe (listToMaybe, mapMaybe)

-- A version only has meaning under its model, so neither can be misplaced.
data Assistance = Assistance
  { assistant :: !String,
    assistantModel :: !(Maybe (String, Maybe String))
  }
  deriving (Eq, Ord, Show)

data Service = Service
  { serviceLabel :: String,
    serviceEmails :: [String],
    serviceNames :: [String],
    serviceModels :: [String]
  }

-- ASCII words joined by single spaces or hyphens. This leaves no room for an
-- address, path, domain or control character.
publicLabel :: String -> Bool
publicLabel label = length label <= 40 && all word (split (`elem` " -") label)
  where
    word part = not (null part) && all (\c -> isAscii c && isAlphaNum c) part

-- The whole display name must read [service] model [version], or the version
-- before the model. One closing parenthesized note is ignored. Anything else
-- keeps the service alone, because an unknown word may name another model.
describe :: Service -> String -> Assistance
describe service display = detail `seq` Assistance (serviceLabel service) detail
  where
    text = unwords (withoutNote (words display))
    bodies = text : mapMaybe (\name -> stripPrefix (unwords (words name) ++ " ") text) (serviceLabel service : serviceNames service)
    -- Prefer the most specific configured model, such as GPT-5 over GPT.
    detail = forced =<< listToMaybe [(model, found) | model <- sortOn (negate . length) (serviceModels service), Just found <- map (version model) bodies]
    -- Evaluate the version now so that it does not retain the message.
    forced pair@(_, found) = maybe 0 length found `seq` Just pair
    version model body
      | body == model = Just Nothing
      | Just (separator : rest) <- stripPrefix model body, separator `elem` " -", numeric rest = Just (Just rest)
      | (leading, ' ' : rest) <- break (== ' ') body, rest == model, numeric leading = Just (Just leading)
      | otherwise = Nothing

-- Up to three dotted numbers of at most three digits. This leaves out years
-- and network addresses.
numeric :: String -> Bool
numeric text = length parts <= 3 && all (\part -> length part `elem` [1 .. 3] && all isDigit part) parts
  where
    parts = split (== '.') text

withoutNote :: [String] -> [String]
withoutNote parts = case break ("(" `isPrefixOf`) parts of
  (kept, note@(_ : _)) | text <- unwords note, ")" `isSuffixOf` text, ')' `notElem` init text -> kept
  _ -> parts

split :: (Char -> Bool) -> String -> [String]
split separator text = case break separator text of
  (part, _ : rest) -> part : split separator rest
  (part, []) -> [part]
