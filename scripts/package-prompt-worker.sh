#!/bin/zsh
set -euo pipefail
fork_root="$(cd "$(dirname "$0")/.." && pwd)"
app_bundle="${1:?Pass the generated app bundle}"
scratch="$fork_root/build/prompt-worker"
swift build --configuration release --package-path "$fork_root/PromptInferenceWorker" --scratch-path "$scratch" --force-resolved-versions
product="$scratch/release"
mkdir -p "$app_bundle/Contents/MacOS" "$app_bundle/Contents/Resources"
cp "$product/PromptInferenceWorker" "$app_bundle/Contents/MacOS/PromptInferenceWorker"
# The worker sets GPU.metallib to this resource before initializing MLX.
cp "$product/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib" "$app_bundle/Contents/Resources/mlx.metallib"
# Remove only the obsolete resource created by the earlier development packager.
if [[ -f "$app_bundle/Contents/MacOS/mlx.metallib" && ! -L "$app_bundle/Contents/MacOS/mlx.metallib" ]]; then rm "$app_bundle/Contents/MacOS/mlx.metallib"; fi
for name in swift-transformers_Hub swift-crypto_Crypto; do
  if [[ -d "$product/$name.bundle" && ! -e "$app_bundle/Contents/Resources/$name.bundle" ]]; then
    ditto "$product/$name.bundle" "$app_bundle/Contents/Resources/$name.bundle"
  fi
done
cp "$fork_root/PromptInferenceWorker/THIRD_PARTY_NOTICES.txt" "$app_bundle/Contents/Resources/PromptWorker-THIRD_PARTY_NOTICES.txt"
codesign --force --sign - "$app_bundle/Contents/MacOS/PromptInferenceWorker"
# This test uses only built-in integers, never model weights or images.
"$app_bundle/Contents/MacOS/PromptInferenceWorker" --self-check > "$app_bundle/Contents/Resources/PromptWorkerSelfCheck.json"
python3 - "$app_bundle" "$fork_root/PromptInferenceWorker/Package.resolved" <<'PY'
from pathlib import Path
import hashlib,json,sys
app=Path(sys.argv[1]); result=json.loads((app/'Contents/Resources/PromptWorkerSelfCheck.json').read_text())
assert result['kind']=='ready' and result['message']=='MLX array evaluation passed; no model weights or images used'
helper=app/'Contents/MacOS/PromptInferenceWorker'
receipt={'schema':1,'selfCheckPassed':True,'sha256':hashlib.sha256(helper.read_bytes()).hexdigest(),
         'dependencyPins':json.loads(Path(sys.argv[2]).read_text())['pins'],
         'modelWeightsBundled':False,'actualInferenceTested':False}
(app/'Contents/Resources/PromptWorkerCapabilities.json').write_text(json.dumps(receipt,indent=2)+'\n')
PY
