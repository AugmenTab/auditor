module ExportOwner (main) where
import Auditor.Config (Mode(..))
import Auditor.Language (Observation(..), Method(..))
import Auditor.Ledger
import Control.Concurrent (threadDelay)
import System.Directory (doesFileExist)
import Data.Time (fromGregorian)

main :: IO ()
main = withLedger "private-ledger.sqlite" Scan $ \ledger -> do
  setScanStatus ledger "PrivateProject" "incomplete"
  writeFile "ready" "ready"
  let wait = do
        done <- doesFileExist "release"
        if done then pure () else threadDelay 20000 >> wait
  wait
  recordCommit ledger (Activity "PrivateProject" "PrivateOwnerToken" (fromGregorian 2023 1 2) "fixture" [Observation (Just "Owner") 2 1 Extension])
  setDeclaration ledger "PrivateProject" "PrivateOwnerToken" Independent
  setScanStatus ledger "PrivateProject" "complete"
