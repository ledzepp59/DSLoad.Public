#!/bin/zsh
# Compile et lance DSLoad sur ce Mac SANS compte développeur (app non signée).
# En attendant l'activation du compte Apple Developer : l'app principale fonctionne
# (NAS, OTP, téléchargements, extraction, barre des menus) ; les extensions Safari et Partager
# passent les liens à l'app ; les widgets affichent l'état relevé par l'app. iCloud nécessite
# la version signée.
set -euo pipefail
cd "$(dirname "$0")/.."

if ! xcodebuild -version >/dev/null 2>&1; then
  XCODE="$(ls -d /Applications/Xcode*.app 2>/dev/null | sort -V | tail -1)"
  echo "✗ Le Terminal n'utilise pas Xcode. Lancez une fois :"
  echo "    sudo xcode-select -s \"${XCODE:-/Applications/Xcode.app}/Contents/Developer\""
  echo "    sudo xcodebuild -license accept && xcodebuild -runFirstLaunch"
  exit 1
fi
if ! command -v xcodegen >/dev/null 2>&1; then
  echo "✗ XcodeGen manque : brew install xcodegen"
  exit 1
fi

echo "→ Génération du projet…"
xcodegen generate --quiet

echo "→ Compilation (1 à 2 minutes la première fois)…"
xcodebuild build \
  -project DSLoad.xcodeproj \
  -scheme DSLoad-macOS \
  -configuration Debug \
  -destination "platform=macOS" \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO \
  -quiet

# Signature locale stable : le Trousseau reconnaît DSLoad d'une compilation à l'autre,
# et « Toujours autoriser » est retenu (avec une signature anonyme, il redemanderait
# après chaque mise à jour). Le certificat est créé une seule fois, sur ce Mac uniquement.
IDENTITY="DSLoad Local Signing"
if ! security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
  echo "→ Création du certificat de signature local (une seule fois)…"
  TMP="$(mktemp -d)"
  cat > "$TMP/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $IDENTITY
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CNF
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cert.cnf" \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
  LEGACY=""
  /usr/bin/openssl pkcs12 -help 2>&1 | grep -q -- "-legacy" && LEGACY="-legacy"
  /usr/bin/openssl pkcs12 -export $LEGACY -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
    -name "$IDENTITY" -out "$TMP/identity.p12" -passout pass:dsload
  security import "$TMP/identity.p12" -k "$HOME/Library/Keychains/login.keychain-db" \
    -P dsload -T /usr/bin/codesign >/dev/null
  rm -rf "$TMP"
fi

echo "→ Installation dans ~/Applications…"
mkdir -p ~/Applications
pkill -x DSLoad 2>/dev/null || true
rm -rf ~/Applications/DSLoad.app
cp -R build/Build/Products/Debug/DSLoad.app ~/Applications/
APP=~/Applications/DSLoad.app
SIGN="$IDENTITY"
if ! codesign --force --sign "$SIGN" "$APP" 2>/dev/null; then
  echo "  (signature locale impossible : signature anonyme, le Trousseau redemandera après chaque mise à jour)"
  SIGN="-"
fi
# Les extensions doivent être isolées (sandbox), sinon macOS refuse de les enregistrer et
# Safari ne les affiche pas. Sans compte développeur, pas d'App Group : l'extension Safari
# transmet alors les liens à l'app par dsload://.
ENT="$(mktemp -t dsload-ext).entitlements"
cat > "$ENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>com.apple.security.app-sandbox</key><true/>
  <key>com.apple.security.network.client</key><true/>
</dict></plist>
PLIST
# Le widget a en plus le droit de LIRE le dossier de DSLoad, où l'app écrit l'état des téléchargements.
WENT="$(mktemp -t dsload-widget).entitlements"
cat > "$WENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>com.apple.security.app-sandbox</key><true/>
  <key>com.apple.security.network.client</key><true/>
  <key>com.apple.security.temporary-exception.files.home-relative-path.read-only</key>
  <array><string>/Library/Application Support/DSLoad/</string></array>
</dict></plist>
PLIST
for EXT in "$APP"/Contents/PlugIns/*.appex; do
  [ -d "$EXT" ] || continue
  case "$EXT" in
    *Widgets.appex) codesign --force --sign "$SIGN" --entitlements "$WENT" "$EXT" ;;
    *) codesign --force --sign "$SIGN" --entitlements "$ENT" "$EXT" ;;
  esac
done
rm -f "$ENT" "$WENT"
codesign --force --sign "$SIGN" "$APP"

# Enregistre l'extension Safari de ~/Applications (et oublie la copie non signée de build/).
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
"$LSREGISTER" -u build/Build/Products/Debug/DSLoad.app 2>/dev/null || true
"$LSREGISTER" -f "$APP" 2>/dev/null || true
for EXT in "$APP"/Contents/PlugIns/*.appex; do
  [ -d "$EXT" ] && pluginkit -a "$EXT" 2>/dev/null || true
done

echo "→ Lancement."
open "$APP"
echo
echo "Extension Safari (version non signée) :"
echo "  1. Safari → Réglages → Avancés → cocher « Afficher les fonctionnalités pour les développeurs web »."
echo "  2. Menu Développement → « Autoriser les extensions non signées » (à refaire après chaque fermeture de Safari)."
echo "  3. Safari → Réglages → Extensions → cocher DSLoad."
# Les widgets déjà posés sur le bureau rechargent la nouvelle version.
killall chronod 2>/dev/null || true
