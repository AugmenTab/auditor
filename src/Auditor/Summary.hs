{-# LANGUAGE OverloadedStrings #-}
module Auditor.Summary (summaryJSON) where

import Auditor.Language (catalogRevision, ruleVersion)
import Auditor.Ledger (Ledger)
import Auditor.Metrics (LanguageMetrics(..), Metrics(..), fullLedgerMetrics)
import Data.ByteString.Lazy (ByteString)
import qualified Data.Map.Strict as Map
import Data.Ratio (denominator, numerator, (%))
import Data.Time (Day)
import Fleece.Aeson (Encoder)
import qualified Fleece.Aeson as Backend
import qualified Fleece.Core as F

data Summary = Summary
  { version :: Int
  , timezone :: String
  , definitions :: Definitions
  , classification :: (String, String)
  , coverage :: (Int, String)
  , languages :: [(String, LanguageMetrics)]
  }

data Definitions = Definitions
  { daysDefinition :: String
  , spanDefinition :: String
  , averageDefinition :: String
  }

summaryJSON :: Ledger -> IO ByteString
summaryJSON ledger = do
  (results, incomplete) <- fullLedgerMetrics ledger
  let summary = Summary
        { version = 1
        , timezone = "UTC"
        , definitions = Definitions
            "Distinct UTC author dates with nonzero language additions or deletions."
            "First and last active UTC dates, inclusive."
            "Active days divided by inclusive calendar years, including zero years and counting partial years once."
        , classification = (ruleVersion, catalogRevision)
        , coverage = (length incomplete, "Observed Git activity only. Missing observations do not establish inactivity.")
        , languages = Map.toAscList results
        }
  pure (Backend.encode summarySchema summary)

summarySchema :: F.Schema Encoder Summary
summarySchema = F.objectNamed "Summary" $
  F.constructor Summary
    F.#+ F.required "schemaVersion" version F.int
    F.#+ F.required "timezone" timezone F.string
    F.#+ F.required "definitions" definitions definitionsSchema
    F.#+ F.required "classification" classification classificationSchema
    F.#+ F.required "coverage" coverage coverageSchema
    F.#+ F.required "languages" languages (F.list languageSchema)

definitionsSchema :: F.Schema Encoder Definitions
definitionsSchema = F.objectNamed "Definitions" $
  F.constructor Definitions
    F.#+ F.required "activeDays" daysDefinition F.string
    F.#+ F.required "span" spanDefinition F.string
    F.#+ F.required "average" averageDefinition F.string

classificationSchema :: F.Schema Encoder (String, String)
classificationSchema = F.objectNamed "Classification" $
  F.constructor (,)
    F.#+ F.required "ruleVersion" fst F.string
    F.#+ F.required "catalogRevision" snd F.string

coverageSchema :: F.Schema Encoder (Int, String)
coverageSchema = F.objectNamed "Coverage" $
  F.constructor (,)
    F.#+ F.required "incompleteSources" fst F.int
    F.#+ F.required "limitation" snd F.string

languageSchema :: F.Schema Encoder (String, LanguageMetrics)
languageSchema = F.objectNamed "Language" $
  F.constructor (\name total ind ai other -> (name, LanguageMetrics total ind ai other))
    F.#+ F.required "language" fst F.string
    F.#+ F.required "overall" (overall . snd) metricsSchema
    F.#+ F.required "independent" (independent . snd) metricsSchema
    F.#+ F.required "ai-assisted" (aiAssisted . snd) metricsSchema
    F.#+ F.required "unassigned" (unassigned . snd) metricsSchema

metricsSchema :: F.Schema Encoder Metrics
metricsSchema = F.objectNamed "Metrics" $
  F.constructor Metrics
    F.#+ F.required "activeDays" activeDays F.int
    F.#+ F.optionalNullable F.EmitNull "span" dateSpan spanSchema
    F.#+ F.optionalNullable F.EmitNull "average" annualAverage fractionSchema
    F.#+ F.required "yearly" annualDays (F.list yearlySchema)
    F.#+ F.required "additions" additions F.int64
    F.#+ F.required "deletions" deletions F.int64

spanSchema :: F.Schema Encoder (Day, Day)
spanSchema = F.objectNamed "Span" $
  F.constructor (,)
    F.#+ F.required "first" fst F.day
    F.#+ F.required "last" snd F.day

fractionSchema :: F.Schema Encoder Rational
fractionSchema = F.objectNamed "Fraction" $
  F.constructor (%)
    F.#+ F.required "numerator" numerator F.integer
    F.#+ F.required "denominator" denominator F.integer

yearlySchema :: F.Schema Encoder (Integer, Int)
yearlySchema = F.objectNamed "Yearly" $
  F.constructor (,)
    F.#+ F.required "year" fst F.integer
    F.#+ F.required "activeDays" snd F.int
