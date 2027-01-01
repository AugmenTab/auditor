"""Guard the production encoding boundary. The CLI fixtures check decoded values."""
import re
from pathlib import Path

files = [*Path('src').rglob('*.hs'), *Path('app').rglob('*.hs')]
encoders = []
for path in files:
    source = re.sub(r'--[^\n]*|\{-(?!#).*?-\}', '', path.read_text(), flags=re.S)
    imports = set(re.findall(r'^import\s+(?:qualified\s+)?([\w.]+)', source, re.M))
    assert not re.search(r'\b(ToJSON|toJSON|toEncoding|encodeFile|unsafePerformIO|unsafeCoerce)\b', source), path
    # Aeson is allowed for reading configuration. Encoding is solely via Fleece.
    if any(name.startswith('Data.Aeson') for name in imports):
        assert path.name == 'Config.hs' and not re.search(r'\b(encode|object|pairs)\b|\.=', source), path
    if 'Fleece.Aeson' in imports:
        encoders.append(path)
        assert 'Fleece.Core' in imports and re.search(r'\bencode\b', source), path
        assert not any('Builder' in name for name in imports), path
        assert not re.search(r'\b(pack|encodeUtf8|fromChunks|fromStrict|concat|intercalate|showLitString)\b|\+\+|<>|\\"', source), path
assert encoders, 'No production Fleece encoder'
