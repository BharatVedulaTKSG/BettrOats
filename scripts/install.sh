#!/usr/bin/env bash
# Builds BettrOats from this checkout, signs it and installs it to /Applications.
#
#   ./scripts/install.sh
#
# Needs an Apple Silicon Mac with macOS 15+ and Swift 6.2+ (Xcode, or the Command Line Tools: xcode-select --install).
# Signing: macOS remembers permissions (Microphone, Accessibility, Screen Recording) per signing identity. An ad-hoc
# signature changes with every build, so you'd allow everything again after each update. This script signs with a
# local self-signed certificate, "BettrOats Local", created in your login keychain the first time (macOS may ask
# for your login password). Set SIGN_IDENTITY to use another one.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/dist/BettrOats.app"
DEST="/Applications/BettrOats.app"

sw_vers -productVersion | awk -F. '$1 < 15 { print "Building BettrOats needs macOS 15 or later (Swift 6.2)."; exit 1 }'
command -v swift >/dev/null || { echo "Swift not found: install Xcode or run xcode-select --install"; exit 1; }

identity="${SIGN_IDENTITY:-}"
if [[ -z "$identity" ]]; then
  for name in "BettrOats Local" "OpenOats Local"; do
    if security find-identity -p codesigning | grep -q "\"$name\""; then identity="$name"; break; fi
  done
fi
if [[ -z "$identity" ]]; then
  echo "Creating the local signing certificate \"BettrOats Local\"…"
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  cat > "$tmp/cert.cnf" <<'CNF'
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=BettrOats Local
[ext]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
CNF
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -keyout "$tmp/key.pem" -out "$tmp/cert.pem" -days 3650 \
    -config "$tmp/cert.cnf" 2>/dev/null
  pass="$(/usr/bin/openssl rand -hex 12)"
  /usr/bin/openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -out "$tmp/id.p12" -passout "pass:$pass" \
    -name "BettrOats Local"
  security import "$tmp/id.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$pass" -T /usr/bin/codesign >/dev/null
  identity="BettrOats Local"
fi

echo "Building…"
SKIP_SIGN=1 SKIP_INSTALL=1 APP_VERSION="${APP_VERSION:-$(git -C "$ROOT" describe --tags --always 2>/dev/null || echo dev)}" \
  "$ROOT/scripts/build_swift_app.sh" >/dev/null
codesign --force --deep -s "$identity" "$APP"

if grep -qs '"state" : "recording"' "$HOME/Library/Application Support/OpenOats/Meetings/"*/meeting.json; then
  echo "A meeting is being recorded. Stop it, then run this again."
  exit 1
fi
if pgrep -x OpenOats >/dev/null; then
  osascript -e 'quit app id "com.openoats.app"' || true
  sleep 2
fi
[[ -d /Applications/OpenOats.app ]] && echo "Note: /Applications/OpenOats.app is still there; remove it so only BettrOats runs."
rm -rf "$DEST"
cp -R "$APP" "$DEST"
open "$DEST"
echo "Installed $DEST, signed as \"$identity\"."
