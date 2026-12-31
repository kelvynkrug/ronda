#!/bin/bash
# Monta dist/Ronda.app a partir do build SwiftPM.
# Uso: scripts/build-app.sh [--install]
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product RondaApp

APP=dist/Ronda.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/RondaApp "$APP/Contents/MacOS/Ronda"
cp packaging/Info.plist "$APP/Contents/Info.plist"
cp -R Sources/RondaPanel/Web "$APP/Contents/Resources/Web"

# O ícone é gerado do código e só é refeito quando ele muda.
ICON=.build/AppIcon.icns
if [ scripts/generate-icon.swift -nt "$ICON" ]; then
  swift scripts/generate-icon.swift .build/AppIcon.iconset
  iconutil -c icns .build/AppIcon.iconset -o .build/AppIcon.tmp.icns
  mv .build/AppIcon.tmp.icns "$ICON"
  rm -rf .build/AppIcon.iconset
fi
cp "$ICON" "$APP/Contents/Resources/AppIcon.icns"

codesign --force --sign - --identifier com.kelvynkrug.ronda "$APP"
echo "OK: $APP"

if [ "${1:-}" = "--install" ]; then
  pkill -x Ronda 2>/dev/null || true
  sleep 1
  rm -rf /Applications/Ronda.app
  ditto "$APP" /Applications/Ronda.app
  open /Applications/Ronda.app || { sleep 2; open /Applications/Ronda.app; }
  echo "Instalado e aberto: /Applications/Ronda.app"
fi
