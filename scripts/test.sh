#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$PROJECT_ROOT"

DERIVED_DATA_DIR="$PROJECT_ROOT/.build/DerivedData"

xcodebuild test \
    -project DeyeMacOS.xcodeproj \
    -scheme DeyeMacOS \
    -destination 'platform=macOS' \
    -configuration Debug \
    -derivedDataPath "$DERIVED_DATA_DIR" \
    -quiet

echo "Unit tests passed (DeyeMacOSTests)."
