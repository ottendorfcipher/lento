#!/bin/zsh
# Builds a release Lento.app into ./build. Pass --install to also copy it to ~/Applications.
set -euo pipefail
cd "${0:A:h}/.."

swift build -c release --product Lento
BIN="$(swift build -c release --show-bin-path)/Lento"

APP=build/Lento.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Lento"
cp Resources/Info.plist "$APP/Contents/Info.plist"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
codesign --force --sign - "$APP" >/dev/null
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
  mkdir -p ~/Applications
  rm -rf ~/Applications/Lento.app
  cp -R "$APP" ~/Applications/
  echo "Installed ~/Applications/Lento.app"
fi
