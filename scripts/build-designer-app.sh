#!/bin/zsh
set -euo pipefail
fork_root="$(cd "$(dirname "$0")/.." && pwd)"
workspace_root="$fork_root"
build_configuration="${1:-debug}"
if [[ "$build_configuration" != "debug" && "$build_configuration" != "release" ]]; then print -u2 "Use debug or release"; exit 1; fi
swift build --configuration "$build_configuration" --package-path "$fork_root" --scratch-path "$workspace_root/build/designer-notch"
app_bundle="$workspace_root/build/Designer Notch.app"
mkdir -p "$app_bundle/Contents/MacOS" "$app_bundle/Contents/Resources"
cp "$workspace_root/build/designer-notch/$build_configuration/DesignerNotch" "$app_bundle/Contents/MacOS/DesignerNotch"
cp "$workspace_root/build/designer-notch/$build_configuration/DesignerNotchChromeHost" "$app_bundle/Contents/MacOS/DesignerNotchChromeHost"
rm -f "$app_bundle/Contents/Resources/Codex-Hooks.md"
cp "$fork_root/THIRD_PARTY_LICENSES" "$app_bundle/Contents/Resources/THIRD_PARTY_LICENSES"
if [[ -f "$fork_root/Assets/Iconeverything/NOTICE.txt" && "${DESIGNER_NOTCH_PUBLIC_BUILD:-0}" != 1 ]]; then
  cp "$fork_root/Assets/Iconeverything/NOTICE.txt" "$app_bundle/Contents/Resources/NOTICE-Iconeverything.txt"
else
  rm -f "$app_bundle/Contents/Resources/NOTICE-Iconeverything.txt"
fi
cp "$fork_root/LICENSE" "$app_bundle/Contents/Resources/LICENSE-BoringNotch"
/bin/zsh "$fork_root/scripts/package-designer-icon.sh" "$app_bundle"
python3 - "$app_bundle" "$workspace_root" <<'PY'
import os,plistlib,sys,pathlib,subprocess
bundle,root=map(pathlib.Path,sys.argv[1:])
info={'CFBundleIdentifier':'io.github.piggyfrog.DesignerNotch','CFBundleName':'设计岛','CFBundleDisplayName':'设计岛','CFBundleExecutable':'DesignerNotch','CFBundleIconFile':'DesignerNotch.icns','CFBundlePackageType':'APPL','CFBundleShortVersionString':'0.14.48','CFBundleVersion':'133','LSMinimumSystemVersion':'14.0','LSUIElement':True,'NSAppleEventsUsageDescription':'设计岛需要读取当前曲目的封面、进度和歌词，并在你使用播放控件时操作音乐。','NSHighResolutionCapable':True}
if os.environ.get('DESIGNER_NOTCH_PUBLIC_BUILD') != '1':
    info['CFBundleIdentifier'] += '.dev'
    info['DesignerIslandDataRoot'] = str(root/'.local-data')
try:
    revision=subprocess.check_output(['git','-C',str(root),'rev-parse','--short','HEAD'],text=True).strip()
    dirty=bool(subprocess.check_output(['git','-C',str(root),'status','--porcelain'],text=True).strip())
    info['DesignerSourceRevision']=revision+('-dirty' if dirty else '')
except subprocess.SubprocessError:
    info['DesignerSourceRevision']='unversioned'
with (bundle/'Contents/Info.plist').open('wb') as f:plistlib.dump(info,f)
PY
"$fork_root/scripts/package-prompt-worker.sh" "$app_bundle"
codesign --force --sign - "$app_bundle/Contents/MacOS/DesignerNotchChromeHost"
codesign --force --sign - "$app_bundle"
print "Built: $app_bundle"
