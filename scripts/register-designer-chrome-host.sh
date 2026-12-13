#!/bin/zsh
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
app="${1:-/Applications/设计岛.app}"
if (( $# > 0 )); then shift; fi
python3 - "$app" "$repo/ChromeExtension/manifest.json" "$@" <<'PY'
import base64
import hashlib
import json
import os
import pathlib
import re
import sys
import tempfile

app, manifest = (pathlib.Path(value) for value in sys.argv[1:3])
extension_ids = sys.argv[3:]
binary = (app / "Contents/MacOS/DesignerNotchChromeHost").resolve()
if not binary.is_file() or not os.access(binary, os.X_OK):
    sys.exit("当前设计岛缺少 Chrome 接收端，请安装支持网页收藏的版本。")

if not extension_ids or extension_ids == [""]:
    public_key = base64.b64decode(json.loads(manifest.read_text())["key"])
    digest = hashlib.sha256(public_key).hexdigest()[:32]
    extension_ids = [digest.translate(str.maketrans("0123456789abcdef", "abcdefghijklmnop"))]
if any(not re.fullmatch("[a-p]{32}", extension_id) for extension_id in extension_ids):
    sys.exit("Chrome 扩展 ID 应为 32 个 a 到 p 的小写字母。")

name = "io.github.piggyfrog.designer_notch"
directory = pathlib.Path.home() / "Library/Application Support/Google/Chrome/NativeMessagingHosts"
directory.mkdir(mode=0o700, parents=True, exist_ok=True)
destination = directory / f"{name}.json"
if destination.is_symlink():
    sys.exit("Chrome 接收端配置是符号链接，注册已停止。")
configuration = {
    "name": name,
    "description": "设计岛 Chrome 收藏接收端",
    "path": str(binary),
    "type": "stdio",
    "allowed_origins": [f"chrome-extension://{extension_id}/" for extension_id in dict.fromkeys(extension_ids)],
}
with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=directory, delete=False) as output:
    json.dump(configuration, output, ensure_ascii=False, indent=2)
    temporary = output.name
os.replace(temporary, destination)
print("已注册设计岛 Chrome 接收端，扩展 ID " + "、".join(dict.fromkeys(extension_ids)))
PY
