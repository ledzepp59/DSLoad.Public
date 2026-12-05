#!/bin/zsh
# Envoie la dernière version de DSLoad (iPhone et iPad) sur TestFlight. Quelques minutes après,
# l'app TestFlight la propose (ou l'installe toute seule) sur tous vos appareils, où qu'ils soient.
#   ./Scripts/testflight.sh
# Prérequis, une seule fois : l'app « DSLoad » créée dans App Store Connect (voir README) et votre
# compte développeur ajouté dans Xcode › Réglages › Comptes. Aucun mot de passe n'est demandé ici :
# Xcode s'occupe de la signature et de l'envoi avec ce compte.
set -euo pipefail
cd "$(dirname "$0")/.."

team="$(sed -nE 's/^DEVELOPMENT_TEAM *= *([A-Z0-9]{10}).*/\1/p' Config/Local.xcconfig 2>/dev/null | head -1)"
if [[ -z "$team" ]]; then
  echo "✗ Config/Local.xcconfig sans DEVELOPMENT_TEAM : lancez d'abord ./Scripts/run-signed.sh."
  exit 1
fi
bundle="$(sed -nE 's/^DSLOAD_BUNDLE_ID *= *([A-Za-z0-9.-]+).*/\1/p' Config/Local.xcconfig | head -1)"
if [[ -z "$bundle" ]]; then
  echo "✗ Config/Local.xcconfig sans DSLOAD_BUNDLE_ID : lancez d'abord ./Scripts/run-signed.sh."
  exit 1
fi
command -v xcodegen >/dev/null || { echo "✗ XcodeGen manque : brew install xcodegen"; exit 1; }

git pull --ff-only -q 2>/dev/null || echo "  (git pull impossible : envoi de la version présente sur ce Mac)"

# Numéro de build croissant exigé par Apple : la date et l'heure, identiques pour l'app et ses extensions.
build="$(date +%Y%m%d%H%M)"
work="${TMPDIR:-/tmp}/dsload-testflight"
rm -rf "$work"
mkdir -p "$work"

cat > "$work/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>signingStyle</key><string>automatic</string>
  <key>teamID</key><string>$team</string>
  <key>uploadSymbols</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
  <key>testFlightInternalTestingOnly</key><true/>
</dict></plist>
PLIST

echo "→ Génération du projet…"
xcodegen generate --quiet

echo "→ Archive iOS (build $build, 2 à 5 minutes)…"
archive() {
  xcodebuild archive \
    -project DSLoad.xcodeproj -scheme DSLoad-iOS -configuration Release \
    -destination "generic/platform=iOS" -archivePath "$work/DSLoad.xcarchive" \
    -allowProvisioningUpdates CURRENT_PROJECT_VERSION="$build" -quiet
}
# Les profils de distribution créés au premier passage ne sont pas encore sur le disque : second essai.
if ! archive && ! archive; then
  echo "✗ L'archive a échoué (voir les lignes « error: » ci-dessus)."
  exit 1
fi

echo "→ Envoi à App Store Connect…"
if ! xcodebuild -exportArchive -archivePath "$work/DSLoad.xcarchive" \
  -exportOptionsPlist "$work/ExportOptions.plist" -exportPath "$work/export" \
  -allowProvisioningUpdates -quiet; then
  echo
  echo "✗ L'envoi a échoué. Le plus souvent :"
  echo "  • l'app n'existe pas encore dans App Store Connect (identifiant de lot $bundle) ;"
  echo "  • Xcode › Réglages › Comptes : le compte développeur n'y est pas, ou doit être reconnecté."
  exit 1
fi

echo
echo "✓ Build $build envoyé. Apple le prépare (5 à 15 minutes), puis TestFlight le propose"
echo "  sur l'iPhone et les iPad (mise à jour automatique si activée dans l'app TestFlight)."
