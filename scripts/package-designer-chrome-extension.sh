#!/bin/zsh
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
output="${1:-$repo/build/DesignerNotch-Chrome-0.1.0.zip}"
python3 - "$repo/ChromeExtension" "$output" <<'PY'
import json
import pathlib
import sys
import zipfile

extension, output = (pathlib.Path(value) for value in sys.argv[1:3])
manifest = json.loads((extension / "manifest.json").read_text())
manifest.pop("key", None)
output.parent.mkdir(parents=True, exist_ok=True)
with zipfile.ZipFile(output, "w", zipfile.ZIP_DEFLATED) as archive:
    archive.writestr("manifest.json", json.dumps(manifest, ensure_ascii=False, indent=2))
    for name in ("background.js", "content.js", "port-rpc.js", "icons/16.png", "icons/48.png", "icons/128.png"):
        archive.write(extension / name, name)
print(output.resolve())
PY
