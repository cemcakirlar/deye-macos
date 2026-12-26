#!/usr/bin/env bash
set -euo pipefail

# ANSI color codes
GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
BOLD='\033[1m'
NC='\033[0m'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$PROJECT_ROOT"

CONFIG="Debug"
DO_CLEAN=false

for arg in "$@"; do
    case "$arg" in
        --release|--Release|-r)
            CONFIG="Release"
            ;;
        --debug|--Debug|-d)
            CONFIG="Debug"
            ;;
        --clean|-c)
            DO_CLEAN=true
            ;;
        --help|-h)
            echo "Usage: ./scripts/build.sh [--debug | --release] [--clean]"
            echo "  --debug, -d   : Compile in Debug configuration (Default)"
            echo "  --release, -r : Compile in Release configuration"
            echo "  --clean, -c   : Clean build cache before compiling"
            exit 0
            ;;
        *)
            echo -e "${RED}Unknown parameter: $arg${NC}"
            exit 1
            ;;
    esac
done

DERIVED_DATA_DIR="$PROJECT_ROOT/.build/DerivedData"
APP_PATH="$DERIVED_DATA_DIR/Build/Products/$CONFIG/DeyeMacOS.app"
BUILD_LOG="${BUILD_LOG:-$PROJECT_ROOT/.build/build-${CONFIG}.log}"

if [ "$DO_CLEAN" = true ]; then
    echo -e "${YELLOW}🧹 Cleaning build cache...${NC}"
    rm -rf "$DERIVED_DATA_DIR"
fi

# Remove the previous app bundle first, so a failed compile can never be
# mistaken for a fresh build because a stale .app was left behind.
rm -rf "$APP_PATH"

# Create the log directory after cleaning and stale-app removal, in case
# BUILD_LOG points inside .build/DerivedData or the removed app bundle.
mkdir -p "$(dirname "$BUILD_LOG")"

echo -e "${BLUE}${BOLD}🔨 Building DeyeMacOS... [Config: $CONFIG]${NC}"
START_TIME=$(date +%s)

# Save the complete xcodebuild output to BUILD_LOG, show it on the console
# without known-benign noise, and keep xcodebuild's real exit status.
# Any line containing "error:" or "BUILD FAILED" is always shown.
set +e
xcodebuild \
    -project DeyeMacOS.xcodeproj \
    -scheme DeyeMacOS \
    -destination 'platform=macOS' \
    -configuration "$CONFIG" \
    -derivedDataPath "$DERIVED_DATA_DIR" \
    build \
    CODE_SIGNING_ALLOWED=NO \
    -quiet 2>&1 | tee "$BUILD_LOG" | awk '
        /IDEDownloadableMetalToolchainCoordinator|IDESimulatorRuntimeVersionCoordinator|Operation not permitted|Supported platforms for the buildables|matching destinations/ {
            if ($0 !~ /(^|[[:space:]])error:/ && $0 !~ /BUILD FAILED/) next
        }
        { print }
    '
PIPELINE_STATUS=("${PIPESTATUS[@]}")
XCODEBUILD_STATUS="${PIPELINE_STATUS[0]}"
LOG_TEE_STATUS="${PIPELINE_STATUS[1]:-1}"
set -e

END_TIME=$(date +%s)
DURATION=$((END_TIME - START_TIME))

if [ "$LOG_TEE_STATUS" -ne 0 ]; then
    echo -e "${RED}❌ Could not write the build log to $BUILD_LOG${NC}"
    exit 1
fi

if [ "$XCODEBUILD_STATUS" -ne 0 ]; then
    echo -e "${RED}❌ Build failed! xcodebuild exited with status ${XCODEBUILD_STATUS}.${NC}"
    echo -e "   📄 Full build log: ${BOLD}${BUILD_LOG}${NC}"
    if [ -s "$BUILD_LOG" ]; then
        echo -e "${RED}--- Build output ---${NC}"
        cat "$BUILD_LOG"
        echo -e "${RED}--- End of build output ---${NC}"
    fi
    exit "$XCODEBUILD_STATUS"
fi

if [ -d "$APP_PATH" ]; then
    # Local ad-hoc codesigning (required for the freshly built app bundle)
    if ! CODESIGN_OUTPUT=$(codesign --force --deep --sign - "$APP_PATH" 2>&1); then
        echo -e "${RED}❌ Ad-hoc codesigning failed for $APP_PATH${NC}"
        if [ -n "$CODESIGN_OUTPUT" ]; then
            echo "$CODESIGN_OUTPUT"
        fi
        exit 1
    fi

    echo -e "${GREEN}✅ Build completed successfully! (${DURATION}s)${NC}"
    echo -e "   📦 Location: ${BOLD}$APP_PATH${NC}"
else
    echo -e "${RED}❌ Build succeeded but $APP_PATH was not found!${NC}"
    echo -e "   📄 Full build log: ${BOLD}${BUILD_LOG}${NC}"
    exit 1
fi
