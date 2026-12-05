#!/bin/zsh
# Compile et lance la version SIGNÉE de DSLoad sur ce Mac (compte Apple Developer requis) :
# extensions Safari et Partager complètes, widgets en direct, synchronisation iCloud.
# Au premier lancement, les réglages et identifiants de la version non signée sont repris.
set -euo pipefail
cd "$(dirname "$0")/.."

if ! xcodebuild -version >/dev/null 2>&1; then
  echo "✗ Le Terminal n'utilise pas Xcode : sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
  exit 1
fi
command -v xcodegen >/dev/null 2>&1 || { echo "✗ XcodeGen manque : brew install xcodegen"; exit 1; }

# Identifiant d'équipe : enregistré une fois dans Config/Local.xcconfig (jamais versionné).
if ! grep -qE '^DEVELOPMENT_TEAM *= *[A-Z0-9]{10}' Config/Local.xcconfig 2>/dev/null; then
  echo "Identifiant d'équipe (developer.apple.com → Account → Membership details → Team ID) :"
  read "TEAM?Team ID : "
  TEAM="${TEAM//[[:space:]]/}"
  if [[ ! "$TEAM" =~ '^[A-Z0-9]{10}$' ]]; then
    echo "✗ « $TEAM » n'est pas un Team ID (10 lettres majuscules ou chiffres)."
    exit 1
  fi
  echo "DEVELOPMENT_TEAM = $TEAM" > Config/Local.xcconfig
  echo "→ Enregistré dans Config/Local.xcconfig"
fi

# Identifiant de l'app, propre à chacun (ex. fr.monnom.DSLoad) : Trousseau, iCloud et TestFlight
# en dépendent, il ne faut plus le changer ensuite.
if ! grep -qE '^DSLOAD_BUNDLE_ID *= *[A-Za-z0-9.-]+' Config/Local.xcconfig; then
  echo "Identifiant de l'app (unique, à vous, ex. fr.monnom.DSLoad) :"
  read "BUNDLE?Identifiant : "
  BUNDLE="${BUNDLE//[[:space:]]/}"
  if [[ ! "$BUNDLE" =~ '^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$' ]]; then
    echo "✗ « $BUNDLE » n'est pas un identifiant valable (lettres, chiffres, tirets, séparés par des points)."
    exit 1
  fi
  echo "DSLOAD_BUNDLE_ID = $BUNDLE" >> Config/Local.xcconfig
  echo "→ Enregistré dans Config/Local.xcconfig"
fi

echo "→ Génération du projet…"
xcodegen generate --quiet

echo "→ Compilation signée (Xcode crée les certificats et profils au besoin)…"
build() {
  xcodebuild build \
    -project DSLoad.xcodeproj \
    -scheme DSLoad-macOS \
    -configuration Release \
    -destination "platform=macOS,arch=$(uname -m)" \
    -derivedDataPath build/signed \
    -allowProvisioningUpdates \
    -allowProvisioningDeviceRegistration \
    -quiet
}
# Les profils créés pendant la première compilation ne sont pas encore sur le disque quand
# Xcode les cherche (« Build input file cannot be found ») : un second passage suffit.
if ! build; then
  echo "→ Nouvel essai (profils de signature tout juste créés)…"
  if ! build; then
    echo
    echo "✗ La signature a échoué. Le plus souvent :"
    echo "  • Xcode → Réglages → Comptes : ajoutez votre identifiant Apple (compte développeur), puis relancez."
    echo "  • Sinon : open DSLoad.xcodeproj, cible DSLoad-macOS → Signing & Capabilities,"
    echo "    choisissez votre équipe et lisez le message affiché, puis relancez ce script."
    exit 1
  fi
fi

echo "→ Installation dans ~/Applications…"
mkdir -p ~/Applications
pkill -x DSLoad 2>/dev/null || true
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
"$LSREGISTER" -u ~/Applications/DSLoad.app 2>/dev/null || true
"$LSREGISTER" -u build/Build/Products/Debug/DSLoad.app 2>/dev/null || true
rm -rf ~/Applications/DSLoad.app
cp -R build/signed/Build/Products/Release/DSLoad.app ~/Applications/
"$LSREGISTER" -f ~/Applications/DSLoad.app 2>/dev/null || true
killall chronod 2>/dev/null || true

echo "→ Lancement."
open ~/Applications/DSLoad.app
echo
echo "macOS peut demander une fois l'accès aux mots de passe de l'ancienne version : « Toujours autoriser »."
echo "Safari : vous pouvez décocher « Autoriser les extensions non signées » (onglet Développeur)."
