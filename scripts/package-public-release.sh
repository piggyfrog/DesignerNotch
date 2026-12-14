#!/bin/zsh
set -euo pipefail

script_root="$(cd "$(dirname "$0")" && pwd)"
source_app="${1:?Pass the built app bundle}"
destination="${2:?Pass an output directory}"
source_info="$source_app/Contents/Info.plist"
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$source_info")
[[ "$version" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]]
name="DesignerNotch-$version-arm64.dmg"
mkdir -p "$destination"
destination="$(cd "$destination" && pwd)"
[[ ! -e "$destination/$name" && ! -e "$destination/$name.sha256" ]]

scratch="$(mktemp -d "${TMPDIR:-/tmp}/designer-notch-release.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
layout="$scratch/image"
app="$layout/设计岛.app"
mkdir -p "$layout"
/usr/bin/ditto --norsrc --noextattr --noacl "$source_app" "$app"
/bin/ln -s /Applications "$layout/Applications"

host="$app/Contents/MacOS/DesignerNotch"
worker="$app/Contents/MacOS/PromptInferenceWorker"
chrome_host="$app/Contents/MacOS/DesignerNotchChromeHost"
binaries=("$host" "$worker")
if [[ -f "$chrome_host" ]]; then
  binaries+=("$chrome_host")
  /bin/cp "$script_root/register-designer-chrome-store-host.sh" "$app/Contents/Resources/"
fi
swift_compatibility="libswiftCompatibilitySpan.dylib"
frameworks="$app/Contents/Frameworks"
for binary in "${binaries[@]}"; do
  [[ "$(/usr/bin/lipo -archs "$binary")" == "arm64" ]]
  /usr/bin/strip -S "$binary"
  # Xcode and Metal toolchain paths are only available on the build machine.
  while IFS= read -r runpath; do
    /usr/bin/install_name_tool -delete_rpath "$runpath" "$binary"
  done < <(/usr/bin/otool -l "$binary" | awk '
    $1 == "cmd" && $2 == "LC_RPATH" {
      getline
      getline
      sub(/^[[:space:]]*path /, "")
      sub(/ \(offset [0-9]+\)$/, "")
      if ($0 ~ /^\// && $0 != "/usr/lib/swift") print
    }')
  if /usr/bin/otool -L "$binary" | awk -v library="@rpath/$swift_compatibility" '
    $1 == library { needs_library = 1 } END { exit !needs_library }
  '; then
    if [[ ! -f "$frameworks/$swift_compatibility" ]]; then
      swift_stdlib_tool="$(xcrun --find swift-stdlib-tool)"
      runtime_source="${swift_stdlib_tool:h}/../lib/swift-6.2/macosx/$swift_compatibility"
      [[ -f "$runtime_source" ]] || { print -u2 "Missing Swift compatibility library: $runtime_source"; exit 1; }
      mkdir -p "$frameworks"
      if [[ "$(/usr/bin/lipo -archs "$runtime_source")" == "arm64" ]]; then
        /bin/cp "$runtime_source" "$frameworks/$swift_compatibility"
      else
        /usr/bin/lipo "$runtime_source" -thin arm64 -output "$frameworks/$swift_compatibility"
      fi
      /usr/bin/codesign --force --sign - "$frameworks/$swift_compatibility"
    fi
    /usr/bin/install_name_tool -add_rpath '@loader_path/../Frameworks' "$binary"
  fi
done

python3 - "$app" "${DESIGNER_NOTCH_LEGACY_WORKER_ROOT:-$(cd "$script_root/.." && pwd)}" "${DESIGNER_NOTCH_SOURCE_REVISION:-}" <<'PY'
import json
import pathlib
import plistlib
import re
import sys

app = pathlib.Path(sys.argv[1]) / "Contents"
metadata = app / "Info.plist"
info = plistlib.loads(metadata.read_bytes())
info["CFBundleIdentifier"] = "io.github.piggyfrog.DesignerNotch"
info.pop("DesignerIslandDataRoot", None)
info.pop("DesignerValidationMode", None)
revision = sys.argv[3] or info.get("DesignerSourceRevision", "")
if re.fullmatch(r"[0-9a-f]{7,40}", revision):
    info["DesignerSourceRevision"] = revision
else:
    info.pop("DesignerSourceRevision", None)
metadata.write_bytes(plistlib.dumps(info))

worker = app / "MacOS" / "PromptInferenceWorker"
payload = worker.read_bytes()
if sys.argv[2]:
    # The older cached worker embeds these C++ __FILE__ paths in diagnostics.
    # Preserve the length of the string prefix and the offset of its suffix.
    prefix = (sys.argv[2].rstrip("/") + "/build/prompt-worker/checkouts/").encode()
    marker = b"[dependency checkout]/"
    assert len(prefix) >= len(marker)
    payload = payload.replace(prefix + b"mlx-swift/Source/Cmlx/",
        marker.ljust(len(prefix), b"/") + b"mlx-swift/Source/Cmlx/")
    worker.write_bytes(payload)

resources = app / "Resources"
(resources / "NOTICE-Iconeverything.txt").unlink(missing_ok=True)
self_check = resources / "PromptWorkerSelfCheck.json"
data = json.loads(self_check.read_text())
self_check.write_text(json.dumps({key: data[key] for key in ("kind", "message")}) + "\n")
binaries = [worker, app / "MacOS" / "DesignerNotch"]
chrome_host = app / "MacOS" / "DesignerNotchChromeHost"
if chrome_host.exists():
    binaries.append(chrome_host)
for file in [metadata, *binaries]:
    if re.search(rb"/Users/[^/\0\s]+/|/private/var/folders/[^/\0]+/", file.read_bytes()):
        raise SystemExit("Local machine path in " + file.name)
PY

/usr/bin/codesign --force --sign - "$worker"
if [[ -f "$chrome_host" ]]; then /usr/bin/codesign --force --sign - "$chrome_host"; fi
python3 - "$app" <<'PY'
import hashlib
import json
import pathlib
import sys

contents = pathlib.Path(sys.argv[1]) / "Contents"
receipt = contents / "Resources" / "PromptWorkerCapabilities.json"
details = json.loads(receipt.read_text())
details["sha256"] = hashlib.sha256((contents / "MacOS" / "PromptInferenceWorker").read_bytes()).hexdigest()
receipt.write_text(json.dumps(details, indent=2) + "\n")
PY
/usr/bin/codesign --force --sign - "$app"
/usr/bin/codesign --verify --deep --strict "$app"
"$worker" --self-check | python3 -c 'import json,sys; assert json.load(sys.stdin)["kind"] == "ready"'
/usr/bin/hdiutil create -srcfolder "$layout" -volname "Designer Notch $version" \
  -format UDZO -imagekey zlib-level=9 "$scratch/$name"
/usr/bin/hdiutil verify "$scratch/$name"
(cd "$scratch" && /usr/bin/shasum -a 256 "$name" > "$name.sha256")
/bin/mv "$scratch/$name" "$scratch/$name.sha256" "$destination/"
