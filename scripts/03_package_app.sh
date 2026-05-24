#!/bin/bash
# ==============================================================================
# Phase 3: Packaging & Integration Stage
# Advantech Router Custom Docker Builder (Generalized Platform Support)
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

BUILD_DIR="./build_workspace"
OUTPUT_DIR="./output"
BUILD_OUTPUT_DIR="${BUILD_DIR}/build_output"
ADVANTECH_BASE_DIR="${BUILD_DIR}/advantech_base"
DOCKER_NEW_DIR="${BUILD_DIR}/docker_new"
APP_NAME="docker"

ADVANTECH_APP_FILE=$(basename "${ADVANTECH_APP_URL}")
DOCKER_TAR="docker-${TARGET_DOCKER_VERSION}-${DOCKER_ARCH}.tgz"
COMPOSE_FILE="docker-compose-${TARGET_COMPOSE_VERSION}-${COMPOSE_ARCH}"

echo "🗜️ ======================================================================"
echo "🗜️ PHASE 3: Repackaging Router App for Platform: ${TARGET_PLATFORM}"
echo "🗜️ ======================================================================"

mkdir -p "${OUTPUT_DIR}"
mkdir -p "${ADVANTECH_BASE_DIR}"
mkdir -p "${DOCKER_NEW_DIR}"

# 1. Unpack original Advantech app and modern Docker binaries
echo "🗜️ Extracting archives..."
rm -rf "${ADVANTECH_BASE_DIR:?}/${APP_NAME}"
tar -xzf "${BUILD_DIR}/${ADVANTECH_APP_FILE}" -C "${ADVANTECH_BASE_DIR}" --no-same-owner

rm -rf "${DOCKER_NEW_DIR:?}/docker"
tar -xzf "${BUILD_DIR}/${DOCKER_TAR}" -C "${DOCKER_NEW_DIR}" --no-same-owner

# 2. Re-organize directory structure inside target app
TARGET_APP_DIR="${ADVANTECH_BASE_DIR}/${APP_NAME}"
mkdir -p "${TARGET_APP_DIR}/lib/modules"

# 3. Copy custom static Docker Engine binaries
echo "⚙️  Copying modern Docker static binaries..."
BINARIES=("dockerd" "docker" "containerd" "containerd-shim-runc-v2" "runc" "docker-init" "docker-proxy")
for bin in "${BINARIES[@]}"; do
    if [ -f "${DOCKER_NEW_DIR}/docker/${bin}" ]; then
        cp -f "${DOCKER_NEW_DIR}/docker/${bin}" "${TARGET_APP_DIR}/bin/${bin}"
        chmod 755 "${TARGET_APP_DIR}/bin/${bin}"
    fi
done

# Copy and set permissions for Docker Compose
echo "⚙️  Copying Docker Compose CLI plugin..."
cp -f "${BUILD_DIR}/${COMPOSE_FILE}" "${TARGET_APP_DIR}/bin/docker-compose"
chmod 755 "${TARGET_APP_DIR}/bin/docker-compose"

# 4. Rename dockerd to dockerd.real to make space for our Trojan Horse wrapper
echo "⚙️  Renaming real dockerd to dockerd.real..."
mv -f "${TARGET_APP_DIR}/bin/dockerd" "${TARGET_APP_DIR}/bin/dockerd.real"

# 5. Inject custom compiled kernel modules and userspace tools
echo "⚙️  Injecting custom compiled kernel modules and userspace tools..."

# Copy kernel modules (.ko files) if any
if [ -d "${BUILD_OUTPUT_DIR}/modules" ] && [ "$(ls -A "${BUILD_OUTPUT_DIR}/modules" 2>/dev/null)" ]; then
    cp -v "${BUILD_OUTPUT_DIR}/modules/"*.ko "${TARGET_APP_DIR}/lib/modules/"
else
    echo "ℹ️  No custom kernel modules found/required in build output modules/."
fi

# Copy firewall binaries (iptables, ebtables)
if [ -d "${BUILD_OUTPUT_DIR}/bin" ] && [ "$(ls -A "${BUILD_OUTPUT_DIR}/bin" 2>/dev/null)" ]; then
    cp -v "${BUILD_OUTPUT_DIR}/bin/"* "${TARGET_APP_DIR}/bin/"
    chmod 755 "${TARGET_APP_DIR}/bin/"*
else
    echo "⚠️ Warning: No firewall binaries found in ${BUILD_OUTPUT_DIR}/bin/!"
fi

# Copy xtables shared libraries and extension folder
if [ -d "${BUILD_OUTPUT_DIR}/lib" ]; then
    cp -av "${BUILD_OUTPUT_DIR}/lib/"* "${TARGET_APP_DIR}/lib/"
else
    echo "⚠️ Warning: No userspace libraries found in ${BUILD_OUTPUT_DIR}/lib/!"
fi

# 6. Inject the Trojan Horse dockerd wrapper script
echo "📝 Injecting Trojan Horse dockerd wrapper script..."
WRAPPER_FILE="${TARGET_APP_DIR}/bin/dockerd"

cat > "${WRAPPER_FILE}" << 'EOF_WRAPPER'
#!/bin/sh
# ==============================================================================
# Advantech Docker Module - Trojan Horse Wrapper Script
# Auto-loads custom kernel modules and sets library paths before starting dockerd
# ==============================================================================

/usr/bin/logger -t docker "INFO: Starting dockerd Trojan Horse wrapper (args: $@)"

MODULES_DIR="/opt/docker/lib/modules"
export LD_LIBRARY_PATH="/opt/docker/lib:$LD_LIBRARY_PATH"

load_module() {
    MOD_PATH="$1"
    MOD_NAME=$(basename "${MOD_PATH}" .ko)
    
    if lsmod | grep -q "^${MOD_NAME}"; then
        /usr/bin/logger -t docker "DEBUG: Kernel module ${MOD_NAME} is already loaded."
    else
        /usr/bin/logger -t docker "INFO: Loading kernel module ${MOD_NAME}..."
        if [ -f "${MOD_PATH}" ]; then
            if insmod "${MOD_PATH}"; then
                /usr/bin/logger -t docker "INFO: Kernel module ${MOD_NAME} loaded successfully."
            else
                /usr/bin/logger -t docker "ERROR: Failed to insmod ${MOD_NAME}!"
            fi
        else
            /usr/bin/logger -t docker "WARNING: Kernel module file ${MOD_PATH} not found!"
        fi
    fi
}

# Load modular modules if present
load_module "${MODULES_DIR}/llc.ko"
load_module "${MODULES_DIR}/stp.ko"
load_module "${MODULES_DIR}/bridge.ko"
load_module "${MODULES_DIR}/br_netfilter.ko"
load_module "${MODULES_DIR}/veth.ko"
load_module "${MODULES_DIR}/overlay.ko"

# Execute the real dockerd daemon, forwarding all original command arguments
/usr/bin/logger -t docker "INFO: Launching real dockerd.real..."
exec /opt/docker/bin/dockerd.real "$@"
EOF_WRAPPER

chmod 755 "${WRAPPER_FILE}"

# 7. Apply init script and config file patches
INIT_FILE="${TARGET_APP_DIR}/etc/init"
if [ -f "$INIT_FILE" ]; then
    echo "🩹 Patching init-script for Docker Compose Plugin and Data Root path..."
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

# Patch data root path in defaults and containerd.toml
echo "🩹 Patching Data Root path in defaults and containerd.toml (/opt/docker_root -> /opt/docker/root)..."
sed -i 's|/opt/docker_root|/opt/docker/root|g' "${TARGET_APP_DIR}/etc/defaults"
sed -i 's|/opt/docker_root|/opt/docker/root|g' "${TARGET_APP_DIR}/etc/containerd.toml"

# 8. Update metadata versions
VERSION_FILE="${TARGET_APP_DIR}/etc/version"
DESC_FILE="${TARGET_APP_DIR}/etc/description"

echo "📝 Updating module version strings to ${TARGET_DOCKER_VERSION}..."
echo -n "${TARGET_DOCKER_VERSION}" > "${VERSION_FILE}"

if [ -f "$DESC_FILE" ]; then
    sed -i "s|20.10.27|${TARGET_DOCKER_VERSION}|g" "$DESC_FILE"
fi

# 9. Repackage everything with root:root ownership and numeric IDs
echo "🗜️ Repackaging Router App (enforcing owner root:root, numeric ID)..."
NEW_APP_FILE="docker-${TARGET_DOCKER_VERSION}.${FIRMWARE_VERSION_SUFFIX}.tgz"

cd "${ADVANTECH_BASE_DIR}"
tar --owner=0 --group=0 --numeric-owner -czf "../../${OUTPUT_DIR}/${NEW_APP_FILE}" "${APP_NAME}"
cd ../../

echo "✅ Phase 3 completed successfully!"
echo "✨ Packaged user-module: ${OUTPUT_DIR}/${NEW_APP_FILE}"
