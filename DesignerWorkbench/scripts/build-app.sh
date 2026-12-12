#!/bin/zsh
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
workspace_root="$(cd "$project_root/.." && pwd)"
swift build --package-path "$project_root" --scratch-path "$workspace_root/build/designer-island"
app_bundle="$workspace_root/build/Designer Island.app"
mkdir -p "$app_bundle/Contents/MacOS"
cp "$workspace_root/build/designer-island/debug/DesignerIsland" "$app_bundle/Contents/MacOS/DesignerIsland"
python3 - "$app_bundle" "$workspace_root" <<'PY'
import plistlib,sys,pathlib
bundle,root=map(pathlib.Path,sys.argv[1:])
info={'CFBundleIdentifier':'io.github.piggyfrog.DesignerNotch.workbench.dev','CFBundleName':'Designer Island','CFBundleExecutable':'DesignerIsland','CFBundlePackageType':'APPL','CFBundleShortVersionString':'0.1.0','CFBundleVersion':'1','LSMinimumSystemVersion':'14.0','LSUIElement':True,'NSHighResolutionCapable':True,'DesignerIslandDataRoot':str(root/'.local-data')}
with (bundle/'Contents/Info.plist').open('wb') as f:plistlib.dump(info,f)
PY
codesign --force --sign - "$app_bundle"
print "Built: $app_bundle"
