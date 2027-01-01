module HistoryAcceptance (main) where

import Auditor.Config (AgentCheck (..), loadConfig)
import Auditor.History (enumerateHistory)
import Auditor.Ledger (Activity (..), Operation (..), completedTokens, recordCommit, withLedger)
import Control.Monad (unless, void)
import Data.List (sort)
import qualified Data.Set as Set
import Data.Time (Day)
import System.Environment (getArgs)

check :: (Eq a, Show a) => String -> a -> a -> IO ()
check label expected actual = unless (expected == actual) $ fail (label ++ " expected " ++ show expected ++ " got " ++ show actual)

main :: IO ()
main = do
  [root, local, remote, name, co, missing, zone] <- getArgs
  let early = read "2023-12-31" :: Day
      late = read "2024-01-01" :: Day
      old = read "2010-02-03" :: Day
      ordinary = [(root, early), (local, late), (remote, old)]
      rows pairs = [(s, h, d) | s <- ["one", "two"], (h, d) <- pairs]
      shallow = [("thin", local, late)]
      seeded = Activity "one" root early Unchecked Nothing "test" []
  withLedger (zone ++ ".sqlite") Scan $ \ledger -> do
    let run mode expected = do
          config <- loadConfig (mode ++ ".json") >>= either fail pure
          (found, incomplete) <- enumerateHistory config ledger
          check (mode ++ " incomplete coverage") ["broken", "lost", "thin"] (sort incomplete)
          check (mode ++ " selected identities, refs and UTC dates") (sort expected) (sort [r | r@(s, _, _) <- found, s /= "broken"])
          let partial = [r | r@("broken", _, _) <- found]
          unless (all (\(_, h, d) -> h /= missing && ("two", h, d) `elem` expected) partial && length partial == length (unique partial)) $ fail "Invalid partial history"
    run "off" (rows ordinary ++ shallow)
    run "names" (rows [(name, early)])
    run "on" (rows (ordinary ++ [(co, late)]) ++ shallow)
    check "enumeration must not mark completion" mempty =<< completedTokens ledger "one"
    void (recordCommit ledger seeded)
    run "off" (filter (/= ("one", root, early)) (rows ordinary ++ shallow))
    check "retain completed activity" (Set.singleton root) =<< completedTokens ledger "one"
  where
    unique [] = []
    unique (x : xs) = x : unique (filter (/= x) xs)
