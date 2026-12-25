#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

usage() {
  cat <<EOF
Usage: Scripts/build.sh [Debug|Release] [--test] [--run] [-- xcodebuild args...]

Generates Austera.xcodeproj from project.yml and builds the app.
Signing comes from Config/Signing.xcconfig (ad-hoc unless Config/Local.xcconfig exists).

  --test   Run the unit tests instead of only building.
  --run    Launch the app after a successful build.
EOF
}

CONFIGURATION=Debug
ACTION=build
RUN=0
EXTRA=()
while [ $# -gt 0 ]; do
  case "$1" in
    Debug|Release) CONFIGURATION="$1"; shift ;;
    --test)        ACTION=test; shift ;;
    -r|--run)      RUN=1; shift ;;
    -h|--help)     usage; exit 0 ;;
    --)            shift; EXTRA=("$@"); break ;;
    *)             usage >&2; exit 1 ;;
  esac
done

command -v xcodegen >/dev/null || { echo "error: xcodegen not found: brew install xcodegen" >&2; exit 1; }
xcodegen generate --quiet

xcodebuild -project Austera.xcodeproj -scheme Austera -configuration "$CONFIGURATION" \
  -derivedDataPath build -destination "platform=macOS,arch=$(uname -m)" \
  "$ACTION" ${EXTRA[@]+"${EXTRA[@]}"}

APP="build/Build/Products/$CONFIGURATION/Austera.app"
echo "Built $APP"
if [ "$RUN" -eq 1 ]; then
  pkill -x Austera || true
  open "$APP"
fi
