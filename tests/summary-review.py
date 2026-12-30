from pathlib import Path
import re
p = Path('src/Auditor/Summary.hs')
assert p.is_file(), 'Missing production summary serialization path'
s = p.read_text()
cabal = Path('auditor.cabal').read_text()
print(cabal, s, sep='\n')
assert 'Auditor.Summary' in cabal
assert not re.search(r'(?im)^\s*(?:#|foreign\b)|\b(?:CPP|TemplateHaskell|QuasiQuotes|unsafePerformIO|unsafeCoerce)\b', s)
s = re.sub(r'--[^\n]*|\{-(?!#).*?-\}', '', s, flags=re.S)
imports = re.findall(r'^import\s+(?:qualified\s+)?([\w.]+)', s, re.M)
allowed = {'Auditor.Metrics','Auditor.Ledger','Auditor.Language','Fleece.Core','Fleece.Aeson','Data.ByteString.Lazy','Data.Int','Data.Integer','Data.List','Data.Map.Strict','Data.Map','Data.Maybe','Data.Ratio','Data.Text','Data.Time','Data.Time.Calendar','Data.Time.Format','Data.Foldable','Data.Bifunctor','Data.Functor','Prelude','GHC.Generics','Control.Applicative','Data.Scientific','Data.String','Data.Proxy'}
assert set(imports) <= allowed, ('unexpected serialization dependency',set(imports)-allowed)
assert re.search(r'import\s+qualified\s+Fleece\.Core\s+as\s+F\b',s)
assert re.search(r'import\s+qualified\s+Fleece\.Aeson\s+as\s+Backend\b',s)
assert re.search(r'import\s+Data\.ByteString\.Lazy\s*\(\s*ByteString\s*\)',s)
assert s.count('ByteString') == 3, 'ByteString is confined to the import and public result type'
assert re.search(r'summaryJSON\s*::\s*Ledger\s*->\s*IO\s+ByteString',s)
assert re.search(r'\bfullLedgerMetrics\b',s)
assert re.search(r'summarySchema\s*::[^=]*F\.Schema\b',s)
assert len(re.findall(r'F\.objectNamed\b',s)) >= 9, 'typed nested object schemas required'
assert len(re.findall(r'F\.Schema\b',s)) >= 9, 'give each object schema a type signature'
assert s.count('Backend.') == 1 and re.search(r'Backend\.encode\s+summarySchema\b',s)
assert re.search(r'(?:pure\s*\(\s*Backend\.encode\s+summarySchema\s+\w+\s*\)|Backend\.encode\s+summarySchema\s*<\$>)',s), 'return backend output directly'
assert not re.search(r'Data\.Aeson|\b(?:ToJSON|toJSON|toEncoding|encodeFile|encodeUtf8|escape|escapeJSON|concat|concatMap|intercalate|replace|showLitChar|showLitString|Builder|rawJSON)\b|\+\+|<>|\\"',s), 'possible JSON construction, escaping or encoding bypass'
assert not re.search(r'(?<!Backend\.)\bencode\b|\bFleece\.Aeson\.',s)
assert not re.search(r'(?im)^\s*(?:build-tool-depends|build-tools|cpp-options|custom-setup)\s*:',cabal)
