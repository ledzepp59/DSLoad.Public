#!/bin/zsh
# Construit l'app iOS et l'installe sur chaque iPhone et iPad appairé à ce Mac et joignable :
# par câble, ou en Wi-Fi sur le même réseau une fois l'appareil appairé une première fois
# par câble (le Mac le retrouve seul ensuite). Les appareils éteints ou hors réseau sont passés.
#   ./Scripts/install-devices.sh            tous les appareils joignables
#   ./Scripts/install-devices.sh "iPhone"   ceux dont le nom contient « iPhone »
set -euo pipefail
cd "$(dirname "$0")/.."

if ! grep -qE '^DEVELOPMENT_TEAM *= *[A-Z0-9]{10}' Config/Local.xcconfig 2>/dev/null; then
  echo "✗ Config/Local.xcconfig sans DEVELOPMENT_TEAM : lancez d'abord ./Scripts/run-signed.sh."
  exit 1
fi
if ! grep -qE '^DSLOAD_BUNDLE_ID *= *[A-Za-z0-9.-]+' Config/Local.xcconfig 2>/dev/null; then
  echo "✗ Config/Local.xcconfig sans DSLOAD_BUNDLE_ID : lancez d'abord ./Scripts/run-signed.sh."
  exit 1
fi

# Dernière version du code (sans bloquer si le dépôt a des modifications locales).
git pull --ff-only -q 2>/dev/null || echo "  (git pull impossible : installation de la version présente sur ce Mac)"

filter="${1:-}"
derived="${TMPDIR:-/tmp}/dsload-ios-build"
list="$(mktemp)"
trap 'rm -f "$list"' EXIT

xcrun devicectl list devices --json-output "$list" >/dev/null 2>&1
# Appareils iOS appairés et joignables (câble ou réseau) : « udid<TAB>nom ».
devices=("${(@f)$(/usr/bin/python3 -I - "$list" "$filter" <<'EOF'
import json, sys
data = json.load(open(sys.argv[1]))
wanted = sys.argv[2].lower()
for d in data["result"]["devices"]:
    hw, props, conn = d.get("hardwareProperties", {}), d.get("deviceProperties", {}), d.get("connectionProperties", {})
    if hw.get("platform") != "iOS" or conn.get("pairingState") != "paired":
        continue
    if hw.get("reality") == "simulated":
        continue
    if conn.get("tunnelState") == "unavailable":
        continue
    name = props.get("name", "")
    if wanted and wanted not in name.lower():
        continue
    print(f"{hw.get('udid')}\t{name}")
EOF
)}")
devices=(${devices:#})
if (( ${#devices} == 0 )); then
  echo "✗ Aucun iPhone ni iPad joignable (allumé, déverrouillé une fois, même Wi-Fi que le Mac)."
  exit 1
fi

command -v xcodegen >/dev/null && xcodegen generate -q
app="$derived/Build/Products/Debug-iphoneos/DSLoad.app"

failed=0
for line in $devices; do
  udid="${line%%$'\t'*}"; name="${line#*$'\t'}"
  # Construire pour cet appareil précis : c'est ce qui ajoute un nouvel appareil au profil de
  # signature (une construction « tout iOS » ne le fait pas). Les suivantes ne refont que la signature.
  echo "→ Construction de l'app pour $name…"
  build() {
    xcodebuild build -project DSLoad.xcodeproj -scheme DSLoad-iOS -destination "platform=iOS,id=$udid" \
      -derivedDataPath "$derived" -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
      -xcconfig Config/Local.xcconfig -quiet
  }
  # Un profil tout juste créé n'est pas encore sur le disque au premier passage : on réessaie une fois.
  if ! build && ! build; then
    echo "  ✗ $name : construction ou signature refusée"
    failed=1
    continue
  fi
  echo "→ Installation sur $name…"
  if xcrun devicectl device install app --device "$udid" "$app" >/dev/null 2>&1; then
    echo "  ✓ $name à jour"
  else
    echo "  ✗ $name injoignable (verrouillé ou hors réseau ?)"
    failed=1
  fi
done
exit $failed
