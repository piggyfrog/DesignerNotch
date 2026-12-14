#!/bin/zsh
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
output="${1:-}"
python3 - "$repo/ChromeExtension" "$output" <<'PY'
import json
import pathlib
import sys
import zipfile

extension = pathlib.Path(sys.argv[1])
manifest = json.loads((extension / "manifest.json").read_text())
output = pathlib.Path(sys.argv[2]) if sys.argv[2] else extension.parent / "build" / f"DesignerNotch-Chrome-{manifest['version']}.zip"
manifest.pop("key", None)
output.parent.mkdir(parents=True, exist_ok=True)
with zipfile.ZipFile(output, "w", zipfile.ZIP_DEFLATED) as archive:
    archive.writestr("manifest.json", json.dumps(manifest, ensure_ascii=False, indent=2))
    files = ("background.js", "content.js", "port-rpc.js", "browser-media.js", "protection.js",
        "capture-transfer.js", "hls.js", "dash.js", "vendor/mux-mp4.min.js", "vendor/mux.js.LICENSE",
        "local-hls.html", "local-hls.css", "local-hls.js", "local-hls-import.js",
        "popup.html", "popup.css", "popup.js", "icons/16.png", "icons/48.png", "icons/128.png")
    for name in files:
        archive.write(extension / name, name)
print(output.resolve())
PY
