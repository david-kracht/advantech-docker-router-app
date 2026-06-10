#!/bin/bash
# ==============================================================================
# build_all.sh — Full Build Pipeline (Phase 1 + 2 + 3)
# Advantech Router Custom Docker Builder
# ==============================================================================
# Usage:
#   bash scripts/build_all.sh
#   TARGET_PLATFORM=RBv4 bash scripts/build_all.sh
#
# Skips Phase 2 if build_output already contains binaries (idempotent).
# Pass --force-rebuild to re-run Phase 2 unconditionally.
# ==============================================================================

set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "${SCRIPT_DIR}/.."

# --- Sourcing Configuration ---
CONFIG_FILE="configs/build.env"
if [ -f "${CONFIG_FILE}" ]; then
    source "${CONFIG_FILE}"
else
    echo "❌ Error: Central configuration file ${CONFIG_FILE} not found!"
    exit 1
fi

FORCE_REBUILD=false
for arg in "$@"; do
    [ "$arg" = "--force-rebuild" ] && FORCE_REBUILD=true
done

echo "🚀 ======================================================================"
echo "🚀 Advantech Custom Docker Builder — Full Pipeline"
echo "🚀 Platform : ${TARGET_PLATFORM}"
echo "🚀 Docker   : ${TARGET_DOCKER_VERSION}"
echo "🚀 Compose  : ${TARGET_COMPOSE_VERSION}"
echo "🚀 runc     : ${TARGET_RUNC_VERSION}"
echo "🚀 ======================================================================"

# Phase 1 — Fetch sources
echo ""
echo "━━━ Phase 1: Fetching sources ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
bash scripts/01_fetch_sources.sh

# Phase 2 — Cross-compile (skip if already done)
BUILD_OUTPUT_DIR="./build_workspace/build_output"
if [ "${FORCE_REBUILD}" = "false" ] && [ -f "${BUILD_OUTPUT_DIR}/bin/xtables-legacy-multi" ]; then
    echo ""
    echo "━━━ Phase 2: Skipped (build_output already present) ━━━━━━━━━━━━━━━━━━━━"
    echo "    Pass --force-rebuild to re-run cross-compilation."
else
    echo ""
    echo "━━━ Phase 2: Cross-compiling networking tools ━━━━━━━━━━━━━━━━━━━━━━━━━━"
    bash scripts/02_patch_and_build.sh
fi

# Phase 3 — Package
echo ""
echo "━━━ Phase 3: Packaging Router App ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
bash scripts/03_package_app.sh

echo ""
echo "🎉 ======================================================================"
echo "🎉 Build complete!"
echo "🎉 Output: output/docker-${TARGET_DOCKER_VERSION}.${FIRMWARE_VERSION_SUFFIX}.tgz"
echo "🎉 ======================================================================"
