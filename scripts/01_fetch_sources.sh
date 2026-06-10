#!/bin/bash
# ==============================================================================
# Phase 1: Download & Source Fetching Stage
# Advantech Router Custom Docker Builder
# ==============================================================================

set -e

# --- Sourcing Configuration ---
CONFIG_FILE="configs/build.env"
if [ -f "${CONFIG_FILE}" ]; then
    source "${CONFIG_FILE}"
else
    echo "❌ Error: Central configuration file ${CONFIG_FILE} not found!"
    exit 1
fi

# Derive filenames from URLs — avoids duplicating version strings
FIRMWARE_SRC_FILE=$(basename "${FIRMWARE_SRC_URL}")
ADVANTECH_APP_FILE=$(basename "${ADVANTECH_APP_URL}")
DOCKER_TAR="docker-${TARGET_DOCKER_VERSION}-${DOCKER_ARCH}.tgz"
COMPOSE_FILE="docker-compose-${TARGET_COMPOSE_VERSION}-${COMPOSE_ARCH}"

DOCKER_BINARY_URL="https://download.docker.com/linux/static/stable/${DOCKER_ARCH}/docker-${TARGET_DOCKER_VERSION}.tgz"
COMPOSE_URL="https://github.com/docker/compose/releases/download/v${TARGET_COMPOSE_VERSION}/docker-compose-linux-${COMPOSE_ARCH}"
RUNC_FILE="runc-${TARGET_RUNC_VERSION}-${RUNC_ARCH}"
RUNC_URL="https://github.com/opencontainers/runc/releases/download/v${TARGET_RUNC_VERSION}/runc.${RUNC_ARCH}"

BUILD_DIR="./build_workspace"

echo "📥 ======================================================================"
echo "📥 PHASE 1: Fetching sources for Platform: ${TARGET_PLATFORM} (${DOCKER_ARCH})"
echo "📥 ======================================================================"

mkdir -p "${BUILD_DIR}"

# 1. Firmware GPL source tarball (platform-independent)
#    URL stored in configs/build.env as FIRMWARE_SRC_URL — the opaque numeric ID
#    in the URL is an Advantech internal identifier, not schema-derived.
if [ -f "${BUILD_DIR}/${FIRMWARE_SRC_FILE}" ]; then
    echo "💾 Firmware GPL source already cached: ${FIRMWARE_SRC_FILE}"
else
    echo "📥 Downloading Advantech firmware GPL source (${FIRMWARE_SRC_FILE})..."
    wget -q --show-progress -O "${BUILD_DIR}/${FIRMWARE_SRC_FILE}" "${FIRMWARE_SRC_URL}"
fi

# 2. Base Advantech Docker App module (platform-specific suffix, e.g. .v3.tgz / .v4.tgz)
#    URL stored in configs/build.env as ADVANTECH_APP_URL per platform.
if [ -f "${BUILD_DIR}/${ADVANTECH_APP_FILE}" ]; then
    echo "💾 Base Advantech Docker app already cached: ${ADVANTECH_APP_FILE}"
else
    echo "📥 Downloading Advantech Docker base module (${ADVANTECH_APP_FILE})..."
    wget -q --show-progress -O "${BUILD_DIR}/${ADVANTECH_APP_FILE}" "${ADVANTECH_APP_URL}"
fi

# 3. Upstream Docker Engine static binaries (arch-namespaced to allow coexistence
#    of multiple platform builds in a shared build_workspace/)
if [ -f "${BUILD_DIR}/${DOCKER_TAR}" ]; then
    echo "💾 Upstream Docker Engine binaries already cached: ${DOCKER_TAR}"
else
    echo "📥 Downloading Docker Engine ${TARGET_DOCKER_VERSION} (${DOCKER_ARCH})..."
    wget -q --show-progress -O "${BUILD_DIR}/${DOCKER_TAR}" "${DOCKER_BINARY_URL}"
fi

# 4. Docker Compose CLI plugin
if [ -f "${BUILD_DIR}/${COMPOSE_FILE}" ] && [ -s "${BUILD_DIR}/${COMPOSE_FILE}" ]; then
    echo "💾 Docker Compose plugin already cached: ${COMPOSE_FILE}"
else
    echo "📥 Downloading Docker Compose ${TARGET_COMPOSE_VERSION} (${COMPOSE_ARCH})..."
    wget -q --show-progress -O "${BUILD_DIR}/${COMPOSE_FILE}" "${COMPOSE_URL}"
fi

# 5. runc — kernel-compatible version (replaces bundled runc from Docker tarball)
# Note: runc must NOT be UPX-compressed — UPX breaks runc's early capability/namespace setup.
if [ -f "${BUILD_DIR}/${RUNC_FILE}" ]; then
    echo "💾 runc binary already cached: ${RUNC_FILE}"
else
    echo "📥 Downloading runc ${TARGET_RUNC_VERSION} (${RUNC_ARCH})..."
    wget -q --show-progress -O "${BUILD_DIR}/${RUNC_FILE}" "${RUNC_URL}"
fi

echo "✨ Phase 1 completed! All dependencies fetched and cached in ${BUILD_DIR}/"
