module ExportOwner (main) where

import Auditor.Config (AgentCheck (..), Mode (..))
import Auditor.Language (Method (..), Observation (..))
import Auditor.Ledger
import Control.Concurrent (threadDelay)
import Data.Time (fromGregorian)
import System.Directory (doesFileExist)

main :: IO ()
main = withLedger "private-ledger.sqlite" Scan $ \ledger -> do
  setScanStatus ledger "PrivateProject" Incomplete
  writeFile "ready" "ready"
  let wait = do
        done <- doesFileExist "release"
        if done then pure () else threadDelay 20000 >> wait
  wait
  recordCommit ledger (Activity "PrivateProject" "PrivateOwnerToken" (fromGregorian 2023 1 2) Unchecked Nothing "fixture" [Observation (Just "Owner") 2 1 Extension])
  setDeclaration ledger "PrivateProject" "PrivateOwnerToken" Independent
  setScanStatus ledger "PrivateProject" Complete
