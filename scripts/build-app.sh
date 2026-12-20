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
# Layered icon (macOS 26+ shows it full-bleed; actool also writes an .icns for older systems).
# Needs Xcode 26 or later; with an older Xcode the app is built without its icon.
ICONS="$(mktemp -d)"
if xcrun actool Resources/AppIcon.icon --compile "$ICONS" --platform macosx \
     --minimum-deployment-target 14.0 --app-icon AppIcon \
     --output-partial-info-plist "$ICONS/partial.plist" >/dev/null 2>&1 \
   && [[ -f "$ICONS/Assets.car" ]]; then
  cp "$ICONS/Assets.car" "$ICONS/AppIcon.icns" "$APP/Contents/Resources/"
else
  echo "warning: actool could not compile Resources/AppIcon.icon (Xcode 26+ needed); building without the icon" >&2
fi
rm -rf "$ICONS"
codesign --force --sign - "$APP" >/dev/null
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
  mkdir -p ~/Applications
  rm -rf ~/Applications/Lento.app
  cp -R "$APP" ~/Applications/
  echo "Installed ~/Applications/Lento.app"
fi
