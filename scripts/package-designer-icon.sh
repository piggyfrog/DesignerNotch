#!/bin/zsh
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
app_bundle="${1:?Pass the Designer Notch app bundle path}"
source_icon="$root/Assets/DesignerNotchIcon.png"
temporary="$(mktemp -d "${TMPDIR:-/tmp}/designer-notch-icon.XXXXXXXX")"
trap 'rm -rf -- "$temporary"' EXIT
iconset="$temporary/DesignerNotch.iconset"
mkdir -p "$iconset" "$app_bundle/Contents/Resources"

for size in 16 32 128 256 512; do
  retina_size=$((size * 2))
  /usr/bin/sips -z "$size" "$size" "$source_icon" \
    --out "$iconset/icon_${size}x${size}.png" >/dev/null
  /usr/bin/sips -z "$retina_size" "$retina_size" "$source_icon" \
    --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done

/usr/bin/iconutil -c icns "$iconset" -o "$app_bundle/Contents/Resources/DesignerNotch.icns"
