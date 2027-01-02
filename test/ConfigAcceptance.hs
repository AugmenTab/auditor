module ConfigAcceptance (main) where

import Auditor.Assistance (Assistance (..))
import Auditor.Config
import Control.Monad (forM_, unless)
import Data.Either (isLeft)
import Data.Maybe (isNothing)
import Data.Time.Calendar (fromGregorian)
import System.Directory (createDirectoryIfMissing, withCurrentDirectory)

check :: String -> Bool -> IO ()
check label ok = unless ok (fail label)

load :: FilePath -> IO Config
load p = loadConfig p >>= either fail pure

main :: IO ()
main = do
  let sample = "/work/examples/auditor.json"
  forM_ ["/work", "/tmp"] $ \cwd -> withCurrentDirectory cwd $ do
    c <- load sample
    check "sample ledger relative to config" (ledgerPath c == "/work/examples/data/ledger.sqlite")
    check "sample aliases relative to config" (lookup "demo" (sourcePaths c) == Just ["/work/examples/repos/main", "/work/examples/repos/copy"])
  createDirectoryIfMissing True "/tmp/settings"
  let readFixture fields = do
        writeFile "/tmp/settings/input.json" ("{\"ledger\":\"/tmp/absolute.db\"," ++ fields ++ "}")
        load "/tmp/settings/input.json"
      src = "\"sources\":[{\"id\":\"s\",\"paths\":[\"moved clone\",\"/other\"],\"default\":\"independent\",\"ranges\":[{\"from\":\"2024-02-28\",\"to\":\"2024-03-02\",\"mode\":\"ai-assisted\"},{\"from\":\"2024-02-29\",\"to\":\"2024-03-01\",\"mode\":\"ai-assisted\"}]},{\"id\":\"t\",\"paths\":[\"missing\"]}]"
  c <- readFixture (src ++ ",\"names\":[\"Ada Example\"],\"emails\":[\"Ada@example.test\",\"a@example.test\"],\"coAuthors\":true,\"languages\":[{\"path\":\"src/odd.m\",\"language\":\"Mercury\"}]")
  check "absolute ledger" (ledgerPath c == "/tmp/absolute.db")
  check "stable source mapping" (sourcePaths c == [("s", ["/tmp/settings/moved clone", "/other"]), ("t", ["/tmp/settings/missing"])])
  check "exact identities" (authorNames c == ["Ada Example"] && authorEmails c == ["Ada@example.test", "a@example.test"] && coAuthors c)
  check "default exclusions" (all (excluded c) ["src/vendor/F.hs", "dist/a", "generated/a", "package-lock.json"] && not (excluded c "src/vendorized/F.hs"))
  check "exact language override" (languageOverride c "src/odd.m" == Just "Mercury" && isNothing (languageOverride c "other/odd.m"))
  let mode = modeOn c "s" (Matched mempty)
  check "inclusive range" (all ((== Just AIAssisted) . mode) [fromGregorian 2024 2 28, fromGregorian 2024 2 29, fromGregorian 2024 3 2])
  check "source default" (mode (fromGregorian 2024 3 3) == Just Independent)
  check "no agents or fallback by default" (null (agentEmails c) && isNothing (modeOn c "t" Unchecked (fromGregorian 2024 2 29)))
  check "no inferred mode" (isNothing (modeOn c "t" NoMatch (fromGregorian 2024 2 29)))
  d <- readFixture (src ++ ",\"names\":[\"Only Name\"],\"exclusions\":[\"scratch\"]")
  check "name only and default coauthor" (not (coAuthors d) && null (authorEmails d))
  check "replace exclusions" (excluded d "src/scratch/x" && not (excluded d "vendor/x"))
  e <- readFixture "\"sources\":[{\"id\":\"s\",\"paths\":[\"new\"]}],\"emails\":[\"e@example.test\"],\"coAuthors\":false,\"exclusions\":[]"
  check "relocation" (sourcePaths e == [("s", ["/tmp/settings/new"])])
  f <- readFixture (src ++ ",\"emails\":[\"dev@example.test\"],\"aiCoAuthorEmails\":[\"claude@example.test\",\"codex@example.test\"],\"fallbackMode\":\"independent\"")
  let resolve key agent = modeOn f key agent (fromGregorian 2024 2 29)
  check "agent addresses stay separate from aliases" (agentEmails f == ["claude@example.test", "codex@example.test"] && authorEmails f == ["dev@example.test"])
  check "range wins over evidence and fallback" (all ((== Just AIAssisted) . resolve "s") [Unchecked, NoMatch, Matched mempty])
  check "source default wins over evidence" (modeOn f "s" (Matched mempty) (fromGregorian 2024 3 3) == Just Independent)
  check "evidence wins over fallback" (map (resolve "t") [Matched mempty, NoMatch, Unchecked] == [Just AIAssisted, Just Independent, Just Independent])
  g <- readFixture (src ++ ",\"authorAddressAliases\":[\"dev.example.test\"],\"aiServices\":[{\"service\":\"Claude\",\"emails\":[\"claude@example.test\"],\"models\":[\"Opus\"]}]")
  check "aliases alone configure an identity" (authorEmails g == ["dev.example.test"] && detectsAgents g && agentAddresses g == ["claude@example.test"])
  check "canonical credit" (recognize g "Claude Opus 5.10" (Just "claude@example.test") == Just (Just (Assistance "Claude" (Just ("Opus", Just "5.10")))))
  check "unlisted address is not a credit" (isNothing (recognize g "Claude Opus 5.10" (Just "Claude@example.test")))
  check "default branch" (map (selectedBranch c) ["s", "t"] == ["main", "main"])
  let branch value = do
        writeFile "/tmp/settings/branch.json" ("{\"ledger\":\"l\",\"names\":[\"N\"],\"sources\":[{\"id\":\"s\",\"paths\":[\"p\"],\"branch\":" ++ value ++ "}]}")
        loadConfig "/tmp/settings/branch.json"
  forM_ ["main", "master", "release/stable", "feature/heads/x", "v1.2", "a@b", "head", "origin", "x-", "d\233j\224", "beef"] $ \name -> do
    loaded <- branch (quoted name)
    check ("accept branch " ++ name) (either (const False) ((== name) . (`selectedBranch` "s")) loaded)
  forM_ (["null", "1", "true", "[]", "{}", "[\"main\"]"] ++ map quoted malformed) $ \value -> do
    loaded <- branch value
    check ("reject branch " ++ value) (isLeft loaded)
  check "email only and disable defaults" (null (authorNames e) && not (coAuthors e) && not (excluded e "vendor/x"))
  where
    quoted text = "\"" ++ concatMap escape text ++ "\""
    escape '\\' = "\\\\"
    escape '\n' = "\\n"
    escape '\0' = "\\u0000"
    escape '\DEL' = "\\u007f"
    escape c = [c]
    malformed =
      ["", " ", "a b", "a\n", "a\0", "a\DEL", "-", "--all", "-main", "@", "@{-1}", "main@{1}", "HEAD", "FETCH_HEAD", "ORIG_HEAD"]
        ++ ["refs/heads/main", "refs/remotes/origin/main", "heads/main", "tags/v1", "remotes/origin/main", "origin/main"]
        ++ ["main^", "main~1", "main^{commit}", "a..b", "a...b", "^main", ":/fix", "main:file", "ma*n", "ma?n", "ma[i]n", "ma\\in"]
        ++ ["/main", "main/", "a//b", ".hidden", "a/.b", "main.", "main.lock", "a.lock/b", replicate 40 'a', replicate 64 '0']
