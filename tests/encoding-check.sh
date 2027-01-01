#!/usr/bin/env bash
# Replace just Fleece's final byte emitter in an isolated probe build. Both
# CLI exports must deliver its bytes unchanged to the destination file.
set -euo pipefail
probe=$(mktemp -d)
trap 'rm -rf "$probe"' EXIT
mkdir "$probe/Fleece"
cat > "$probe/Fleece/Aeson.hs" <<'HS'
{-# LANGUAGE PackageImports #-}
module Fleece.Aeson (module Backend, encode) where
import "json-fleece-aeson" Fleece.Aeson as Backend hiding (encode)
import qualified "json-fleece-aeson" Fleece.Aeson as Real
import qualified Data.ByteString.Lazy.Char8 as Bytes
encode schema value = Real.encode schema value `seq` Bytes.pack "fleece-probe"
HS
cabal exec --offline -- ghc --make -dynamic -i"$probe" -isrc -outputdir "$probe" app/Main.hs -o "$probe/probe"
cd "$probe"
echo '{"ledger":"db","names":["Fixture"],"sources":[]}' >auditor.json
/tmp/auditor scan
for version in 1 2 3; do
  ./probe export --summary-version "$version"
  printf fleece-probe | cmp - summary.json
done
