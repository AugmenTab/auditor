module Main where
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
  recordCommit ledger (Activity "PrivateProject" "PrivateOwnerToken" (fromGregorian 2023 1 2) [("Owner",2,1)] [])
  setDeclaration ledger "PrivateProject" "PrivateOwnerToken" "independent"
  setScanStatus ledger "PrivateProject" "complete"
