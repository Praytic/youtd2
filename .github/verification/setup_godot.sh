#!/usr/bin/env bash
# Install the same engine for headless replay and export.
set -euo pipefail
cd "${RUNNER_TEMP:?}"
url=https://github.com/godotengine/godot-builds/releases/download/4.3-stable
curl -fsSL --retry 3 "$url/Godot_v4.3-stable_linux.x86_64.zip" -o godot.zip
echo '7de56444b130b10af84d19c7e0cf63cf9e9937ee4ba94364c3b7dd114253ca21  godot.zip' | sha256sum -c -
unzip -qo godot.zip
mv Godot_v4.3-stable_linux.x86_64 godot
if [[ ${1:-} = --export ]]; then
  curl -fsSL --retry 3 "$url/Godot_v4.3-stable_export_templates.tpz" -o export.tpz
  echo '476366caf0fd45a8f24136cf9cf1dc0bc2b96f7c82d53e5f82200b55aefd07b286d283fd6f1ce29e0de70648c5a51d3b12f96c6d4fafd4e8c4878ecda6406d6a  export.tpz' | sha512sum -c -
  unzip -qo export.tpz
  mkdir -p "$HOME/.local/share/godot/export_templates"
  mv templates "$HOME/.local/share/godot/export_templates/4.3.stable"
  curl -fsSL --retry 3 https://github.com/godotengine/webrtc-native/releases/download/1.2.2-stable/godot-extension-webrtc_native.zip -o webrtc.zip
  echo '98e9446921740d995bd9ca1be48798dc3c2ceed51e044a25ce18b3cff11f56e5  webrtc.zip' | sha256sum -c -
  unzip -qo webrtc.zip -d "$GITHUB_WORKSPACE/webrtc"
fi
