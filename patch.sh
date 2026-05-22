#!/bin/bash

# ==============================================================================
# Advantech Router App - Docker Updater & Repackager (v3)
# Fix: Erzwingt root:root Ownership im tar-Archiv zur Kompatibilität.
# ==============================================================================

set -e

# --- PARAMETER KONFIGURATION ---
TARGET_DOCKER_VERSION="29.5.2"
TARGET_COMPOSE_VERSION="2.32.4"
DOCKER_ARCH="armhf" 
COMPOSE_ARCH="armv7"
DOCKER_BASE_URL="https://download.docker.com/linux/static/stable/${DOCKER_ARCH}"
COMPOSE_BASE_URL="https://github.com/docker/compose/releases/download/v${TARGET_COMPOSE_VERSION}/docker-compose-linux-${COMPOSE_ARCH}"
ADVANTECH_APP_URL="https://icr.advantech.com/products/software/user-modules/download/1211/docker-20.10.27.v3.tgz"
ADVANTECH_APP_FILE=$(basename "${ADVANTECH_APP_URL}")
BUILD_DIR="./build_workspace"
OUTPUT_DIR="./output"
APP_NAME="docker"

echo "🚀 Starte Build-Prozess (v3) für Advantech Docker App (Ziel: v$TARGET_DOCKER_VERSION, Compose: v$TARGET_COMPOSE_VERSION)"

mkdir -p "${BUILD_DIR}/advantech_base"
mkdir -p "${BUILD_DIR}/docker_new"
mkdir -p "${OUTPUT_DIR}"

# 1. Downloads
if [ ! -f "${BUILD_DIR}/${ADVANTECH_APP_FILE}" ]; then
    wget -q --show-progress -O "${BUILD_DIR}/${ADVANTECH_APP_FILE}" "${ADVANTECH_APP_URL}"
fi
DOCKER_TAR="docker-${TARGET_DOCKER_VERSION}.tgz"
if [ ! -f "${BUILD_DIR}/${DOCKER_TAR}" ]; then
    wget -q --show-progress -O "${BUILD_DIR}/${DOCKER_TAR}" "${DOCKER_BASE_URL}/${DOCKER_TAR}"
fi

# 1.1 Download Docker Compose
if [ ! -f "${BUILD_DIR}/docker-compose-${TARGET_COMPOSE_VERSION}-${COMPOSE_ARCH}" ]; then
    wget -q --show-progress -O "${BUILD_DIR}/docker-compose-${TARGET_COMPOSE_VERSION}-${COMPOSE_ARCH}" "${COMPOSE_BASE_URL}"
fi

# 2. Entpacken
# Warnung unterdrücken, falls tar versucht owner zu setzen, die wir lokal nicht haben
tar -xzf "${BUILD_DIR}/${ADVANTECH_APP_FILE}" -C "${BUILD_DIR}/advantech_base" --no-same-owner
tar -xzf "${BUILD_DIR}/${DOCKER_TAR}" -C "${BUILD_DIR}/docker_new" --no-same-owner

# 3. Metadaten auslesen
VERSION_FILE="${BUILD_DIR}/advantech_base/${APP_NAME}/etc/version"
DESC_FILE="${BUILD_DIR}/advantech_base/${APP_NAME}/etc/description"

# Stelle sicher, dass wir nur reine Linux-Zeilenumbrüche haben (dos2unix Fallback)
tr -d '\r' < "$VERSION_FILE" > "${VERSION_FILE}.tmp" && mv "${VERSION_FILE}.tmp" "$VERSION_FILE"
BASE_VERSION=$(cat "$VERSION_FILE" | tr -d '[:space:]')
echo "   -> Gefundene Basis-Version: ${BASE_VERSION}"

# 4. Patching (Binaries & Plugins)
BINARIES=("dockerd" "docker" "containerd" "containerd-shim-runc-v2" "runc" "docker-init" "docker-proxy")
for bin in "${BINARIES[@]}"; do
    if [ -f "${BUILD_DIR}/docker_new/docker/${bin}" ]; then
        cp -f "${BUILD_DIR}/docker_new/docker/${bin}" "${BUILD_DIR}/advantech_base/${APP_NAME}/bin/${bin}"
        chmod 755 "${BUILD_DIR}/advantech_base/${APP_NAME}/bin/${bin}"
    fi
done

# Copy and set permissions for Docker Compose
cp -f "${BUILD_DIR}/docker-compose-${TARGET_COMPOSE_VERSION}-${COMPOSE_ARCH}" "${BUILD_DIR}/advantech_base/${APP_NAME}/bin/docker-compose"
chmod 755 "${BUILD_DIR}/advantech_base/${APP_NAME}/bin/docker-compose"

# 5. Metadaten Update
# echo mit -n verhindert unerwartete Zeilenumbrüche am Ende der Datei
echo -n "${TARGET_DOCKER_VERSION}" > "$VERSION_FILE"

if [ -f "$DESC_FILE" ]; then
    sed -i "s|${BASE_VERSION}|${TARGET_DOCKER_VERSION}|g" "$DESC_FILE"
fi

# 5b. Patching init script to handle docker-compose plugin symlinking
INIT_FILE="${BUILD_DIR}/advantech_base/${APP_NAME}/etc/init"
if [ -f "$INIT_FILE" ]; then
    echo "   -> Patche init-Skript für Docker Compose Plugin und Data Root Pfad..."
    python3 - << 'EOF_PYTHON'
with open('build_workspace/advantech_base/docker/etc/init', 'r') as f:
    content = f.read()

# 1) Redirect DATA_ROOT from /opt/docker_root to /opt/docker/root
content = content.replace('DATA_ROOT="/opt/docker_root"', 'DATA_ROOT="/opt/docker/root"')

# 2) Ensure data root directory exists before containerd starts (idempotent)
mkdir_target = 'echo -n "  Starting $CONEXEC: "'
mkdir_insertion = """        echo -n "  Ensuring data root exists: "
        /bin/mkdir -p "$DATA_ROOT"
        echo "done"

"""
if mkdir_target in content and 'Ensuring data root exists' not in content:
    content = content.replace(mkdir_target, mkdir_insertion + mkdir_target)

# 3) Insert Compose CLI plugin symlinks in start section
start_target = 'echo -n "  Creating $MODNAME group: "'
start_insertion = """        # Ensure Docker CLI plugin directories and symlink for docker-compose exist
        echo -n "  Setting up docker-compose plugin symlink: "
        ERR_PLUGIN=0
        /bin/mkdir -p /root/.docker/cli-plugins || ERR_PLUGIN=1
        /bin/ln -sf $BIN_PATH/docker-compose /root/.docker/cli-plugins/docker-compose || ERR_PLUGIN=1
        /bin/mkdir -p /usr/libexec/docker/cli-plugins 2>/dev/null && \\
        /bin/ln -sf $BIN_PATH/docker-compose /usr/libexec/docker/cli-plugins/docker-compose 2>/dev/null || true
        if [ $ERR_PLUGIN != 0 ]; then
                echo "failed"
                RETVAL=12
        else
                echo "done"
        fi

"""
if start_target in content and 'Setting up docker-compose' not in content:
    content = content.replace(start_target, start_insertion + start_target)

# 4) Insert Compose symlink cleanup in stop section
stop_target = 'echo -n "  Stopping interface $IFNAME: "'
stop_insertion = """        echo -n "  Removing docker-compose plugin symlinks: "
        /bin/rm -f /root/.docker/cli-plugins/docker-compose 2>/dev/null || true
        /bin/rm -f /usr/libexec/docker/cli-plugins/docker-compose 2>/dev/null || true
        echo "done"

"""
if stop_target in content and 'Removing docker-compose' not in content:
    content = content.replace(stop_target, stop_insertion + stop_target)

with open('build_workspace/advantech_base/docker/etc/init', 'w') as f:
    f.write(content)
EOF_PYTHON
fi

# 5c. Patch data root path in defaults and containerd.toml
echo "   -> Patche Data Root Pfad in defaults und containerd.toml: /opt/docker_root -> /opt/docker/root"
sed -i 's|/opt/docker_root|/opt/docker/root|g' "${BUILD_DIR}/advantech_base/${APP_NAME}/etc/defaults"
sed -i 's|/opt/docker_root|/opt/docker/root|g' "${BUILD_DIR}/advantech_base/${APP_NAME}/etc/containerd.toml"

# 6. Repackaging (CRITICAL FIX: --owner=0 --group=0)
echo "🗜️ Packe neue Router App (erzwinge root:root)..."
SUFFIX=$(echo "$ADVANTECH_APP_FILE" | grep -o '\.v[0-9]\.tgz$')
if [ -z "$SUFFIX" ]; then SUFFIX=".tgz"; fi
NEW_APP_FILE="docker-${TARGET_DOCKER_VERSION}${SUFFIX}"

cd "${BUILD_DIR}/advantech_base"
# --owner=0 und --group=0 simulieren, dass root die Datei gepackt hat.
# --numeric-owner zwingt tar, die IDs 0 statt den Namen "root" zu schreiben.
tar --owner=0 --group=0 --numeric-owner -czf "../../${OUTPUT_DIR}/${NEW_APP_FILE}" "${APP_NAME}"
cd ../../

echo "✅ Fertig! Neue App: ${OUTPUT_DIR}/${NEW_APP_FILE}"