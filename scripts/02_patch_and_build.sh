#!/bin/bash
# ==============================================================================
# Phase 2: LTIB Build & Module Compilation Stage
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
# Filename derived from URL — tracks configs/build.env automatically
FIRMWARE_SRC_FILE=$(basename "${FIRMWARE_SRC_URL}")
ADVANTECH_APP_FILE=$(basename "${ADVANTECH_APP_URL}")
FIRMWARE_SRC_DIR="${BUILD_DIR}/firmware_src"
CONFIGS_DIR="./configs"
BUILD_OUTPUT_DIR="${BUILD_DIR}/build_output"

echo "🔨 ======================================================================"
echo "🔨 PHASE 2: Building for Platform: ${TARGET_PLATFORM} (${TOOLCHAIN_PREFIX})"
echo "🔨 ======================================================================"

# 1. Extract firmware source code if not already done
if [ -d "${FIRMWARE_SRC_DIR}" ] && [ -f "${FIRMWARE_SRC_DIR}/ltib" ]; then
    echo "💾 Firmware source already extracted in ${FIRMWARE_SRC_DIR}"
else
    echo "🗜️ Extracting firmware GPL source code (this might take a few seconds)..."
    mkdir -p "${FIRMWARE_SRC_DIR}"
    tar -xf "${BUILD_DIR}/${FIRMWARE_SRC_FILE}" -C "${FIRMWARE_SRC_DIR}"
    echo "✨ Firmware source extracted successfully!"
fi

# 2. Patch LTIB to bypass host checks (IDEMPOTENT)
# Strategy: inject 'return 1;' as the first statement inside each blocking sub.
# Works regardless of whether the opening brace is on the same line as 'sub'
# (older firmware style) or on the next line (newer firmware style).
echo "🩹 Patching LTIB host checks to ensure compatibility with build container..."
LTIB_SCRIPT="${FIRMWARE_SRC_DIR}/ltib"

patch_ltib_sub() {
    local subname="$1"
    # Check if already patched (our marker comment is present inside the sub)
    if grep -q "# bypassed-${subname}" "${LTIB_SCRIPT}"; then
        echo "   -> ${subname} already patched, skipping."
        return 0
    fi
    # Find the line number of 'sub <name>' declaration
    local decl_line
    decl_line=$(grep -n "^sub ${subname}" "${LTIB_SCRIPT}" | head -1 | cut -d: -f1)
    if [ -z "${decl_line}" ]; then
        echo "   -> WARNING: Could not locate 'sub ${subname}' in LTIB, skipping."
        return 0
    fi
    # Find the opening brace '{' — it may be on the same line or the next
    local brace_line
    brace_line=$(awk "NR>=${decl_line} && /\{/ {print NR; exit}" "${LTIB_SCRIPT}")
    if [ -z "${brace_line}" ]; then
        echo "   -> WARNING: Could not find opening brace for 'sub ${subname}', skipping."
        return 0
    fi
    # Insert 'return 1; # bypassed-<name>' immediately after the opening brace line
    sed -i "${brace_line}a\    return 1; # bypassed-${subname}" "${LTIB_SCRIPT}"
    echo "   -> Patched ${subname} (decl line ${decl_line}, brace line ${brace_line})."
}

patch_ltib_sub check_basic_deps
patch_ltib_sub check_sudo_setup
patch_ltib_sub legacy_rpm_fixups
patch_ltib_sub check_spoofing
patch_ltib_sub host_checks

# 3. Apply Kernel Config Patch (Append fragment to platforms kernel config)
PLATFORM_DIR="${FIRMWARE_SRC_DIR}/config/platform/${TARGET_PLATFORM}"
KERNEL_CONFIG="${PLATFORM_DIR}/linux-6.1.x.config"

if [ ! -f "${KERNEL_CONFIG}" ]; then
    echo "❌ Error: Could not find kernel config at ${KERNEL_CONFIG}!"
    exit 1
fi

echo "🩹 Patching platform kernel config at ${KERNEL_CONFIG}..."
if grep -q "CONFIG_OVERLAY_FS" "${KERNEL_CONFIG}"; then
    echo "💾 Kernel configurations already patched."
else
    cat "${CONFIGS_DIR}/docker-kernel.cfg" >> "${KERNEL_CONFIG}"
    echo "   -> Appended configs/docker-kernel.cfg to linux-6.1.x.config."
fi

# 4. Enable PKG_IPTABLES and PKG_EBTABLES in the LTIB defconfigs
echo "🩹 Activating iptables and ebtables packages in platform defconfigs..."
if [ -f "${PLATFORM_DIR}/defconfig" ]; then
    DEFCONFIGS=("${PLATFORM_DIR}/defconfig")
else
    DEFCONFIGS=("${PLATFORM_DIR}/defconfig-cz" "${PLATFORM_DIR}/defconfig-tw")
fi

for DEFCONFIG in "${DEFCONFIGS[@]}"; do
    if [ -f "${DEFCONFIG}" ]; then
        sed -i 's/.*CONFIG_PKG_IPTABLES.*/CONFIG_PKG_IPTABLES=y/' "${DEFCONFIG}"
        sed -i 's/.*CONFIG_PKG_EBTABLES.*/CONFIG_PKG_EBTABLES=y/' "${DEFCONFIG}"
        
        grep -q "CONFIG_PKG_IPTABLES" "${DEFCONFIG}" || echo "CONFIG_PKG_IPTABLES=y" >> "${DEFCONFIG}"
        grep -q "CONFIG_PKG_EBTABLES" "${DEFCONFIG}" || echo "CONFIG_PKG_EBTABLES=y" >> "${DEFCONFIG}"
        echo "   -> Activated PKG_IPTABLES & PKG_EBTABLES in $(basename "${DEFCONFIG}")."
    fi
done

# 4b. Patch mkimage to bypass missing settings file
MKIMAGE_SCRIPT="${PLATFORM_DIR}/mkimage"
if [ -f "${MKIMAGE_SCRIPT}" ]; then
    sed -i 's/cat \$DEV_IMAGE\/etc\/defaults\/settings\*/cat \$DEV_IMAGE\/etc\/defaults\/settings\* 2>\/dev\/null || true/' "${MKIMAGE_SCRIPT}"
    echo "   -> Patched mkimage script successfully."
fi

# 4c. Patch kernel template and spec to use the correct CROSS_COMPILE prefix
KERNEL_TMPL="${FIRMWARE_SRC_DIR}/dist/lfs-5.1/kernel/kernel-common.tmpl"
if [ -f "${KERNEL_TMPL}" ]; then
    sed -i "s/CROSS_COMPILE=[^ ]*/CROSS_COMPILE=${TOOLCHAIN_PREFIX}/g" "${KERNEL_TMPL}"
    echo "   -> Patched kernel-common.tmpl successfully."
fi

KERNEL_SPEC="${FIRMWARE_SRC_DIR}/tmp/kernel-6.1.x-${TARGET_PLATFORM}.spec"
if [ -f "${KERNEL_SPEC}" ]; then
    sed -i "s/CROSS_COMPILE=[^ ]*/CROSS_COMPILE=${TOOLCHAIN_PREFIX}/g" "${KERNEL_SPEC}"
    echo "   -> Patched kernel spec successfully."
fi

# 4d. Patch iptables.spec dynamically using target toolchain prefix
IPTABLES_SPEC="${FIRMWARE_SRC_DIR}/dist/lfs-5.1/iptables/iptables.spec"
if [ -f "${IPTABLES_SPEC}" ]; then
    echo "🩹 Patching iptables.spec to force cross-compilation with prefix ${TOOLCHAIN_PREFIX}..."
    sed -i 's|PKG_CONFIG=/bin/false ||g' "${IPTABLES_SPEC}"
    sed -i 's|CC=[^ ]*gcc AR=[^ ]*ar RANLIB=[^ ]*ranlib STRIP=[^ ]*strip ||g' "${IPTABLES_SPEC}"
    
    sed -i "s|./configure --prefix=%{_prefix}|PKG_CONFIG=/bin/false CC=${TOOLCHAIN_PREFIX}gcc AR=${TOOLCHAIN_PREFIX}ar RANLIB=${TOOLCHAIN_PREFIX}ranlib STRIP=${TOOLCHAIN_PREFIX}strip ./configure --prefix=%{_prefix}|g" "${IPTABLES_SPEC}"
    echo "   -> Patched iptables.spec successfully."
fi

# 4e. Patch ebtables.spec dynamically using target toolchain prefix
EBTABLES_SPEC="${FIRMWARE_SRC_DIR}/dist/lfs-5.1/ebtables/ebtables.spec"
if [ -f "${EBTABLES_SPEC}" ]; then
    echo "🩹 Patching ebtables.spec to force cross-compilation with prefix ${TOOLCHAIN_PREFIX}..."
    sed -i 's|CC=[^ ]*gcc ||g' "${EBTABLES_SPEC}"
    
    sed -i "s|make static|make static CC=${TOOLCHAIN_PREFIX}gcc|g" "${EBTABLES_SPEC}"
    echo "   -> Patched ebtables.spec successfully."
fi

# 5. Build the Docker Build Environment Container
echo "🐳 Building builder container..."
docker build -t advantech-docker-builder:latest -f build_env/Dockerfile .

# 6. Create the Container Build Helper Script
echo "📝 Writing container build helper script..."
CONTAINER_BUILD_SCRIPT="${FIRMWARE_SRC_DIR}/container_build.sh"

cat > "${CONTAINER_BUILD_SCRIPT}" << EOF_CONTAINER
#!/bin/bash
set -e
WORKSPACE_DIR="/home/builder/workspace"
FIRMWARE_DIR="\${WORKSPACE_DIR}/build_workspace/firmware_src"
cd "\${FIRMWARE_DIR}"

# Dynamically prepend all installed toolchain binary paths to PATH
export PATH=\$(ls -d /opt/toolchain/*/bin 2>/dev/null | tr '\\n' ':')\$PATH

echo "🔄 [Container] Initializing LTIB platform configuration for ${TARGET_PLATFORM}..."
echo "CONFIG_PLATFORM_${TARGET_PLATFORM}=y" > .config
echo 'CONFIG_PLATFORM_DIR="config/platform/${TARGET_PLATFORM}"' >> .config

if [ -f "config/platform/${TARGET_PLATFORM}/defconfig" ]; then
    cp -v "config/platform/${TARGET_PLATFORM}/defconfig" "config/platform/${TARGET_PLATFORM}/.config"
else
    cp -v "config/platform/${TARGET_PLATFORM}/defconfig-cz" "config/platform/${TARGET_PLATFORM}/.config"
fi

# Pre-create the LTIB host package sentinel so host_checks() returns immediately
# without trying to download/build host packages (e.g. mkspooflinks) from the network.
# This is the official LTIB bypass path: host_checks() returns early if this file exists.
echo "🩹 [Container] Pre-creating LTIB host_wait_warning sentinel to skip host package build..."
touch .host_wait_warning27

echo "🏗️ [Container] Preparing (unpacking) iptables sources..."
./ltib --batch -p iptables -m prep
echo "🏗️ [Container] Building and installing iptables..."
./ltib --batch -p iptables -m scbuild
./ltib --batch -p iptables -m scinstall

echo "🏗️ [Container] Preparing (unpacking) ebtables sources..."
./ltib --batch -p ebtables -m prep
echo "🏗️ [Container] Building and installing ebtables..."
./ltib --batch -p ebtables -m scbuild
./ltib --batch -p ebtables -m scinstall

echo "✅ [Container] All components compiled successfully for ${TARGET_PLATFORM}!"
EOF_CONTAINER

chmod +x "${CONTAINER_BUILD_SCRIPT}"

# Clean up dev directory conflicts
if [ -d "${FIRMWARE_SRC_DIR}/rootfs/${TARGET_PLATFORM}/dev" ]; then
    mv "${FIRMWARE_SRC_DIR}/rootfs/${TARGET_PLATFORM}/dev" "${FIRMWARE_SRC_DIR}/rootfs/${TARGET_PLATFORM}/dev.old.$$" || true
fi

echo "🧹 Cleaning up any stale compilation directories..."
rm -rf "${FIRMWARE_SRC_DIR}/rootfs/${TARGET_PLATFORM}/dev.old."*
rm -rf "${FIRMWARE_SRC_DIR}/rpm/${TARGET_PLATFORM}/BUILD/iptables-"*
rm -rf "${FIRMWARE_SRC_DIR}/rpm/${TARGET_PLATFORM}/BUILD/ebtables-"*
mkdir -p "${FIRMWARE_SRC_DIR}/rootfs/${TARGET_PLATFORM}/dev"

# 7. Execute compilation inside Docker container
echo "🐳 Running build container to compile modules and tools..."
docker run --rm --privileged \
    -v "$(pwd):/home/builder/workspace" \
    advantech-docker-builder:latest \
    /bin/bash /home/builder/workspace/build_workspace/firmware_src/container_build.sh

# 8. Harvest compiled binaries, libraries, and modules
echo "🌾 Harvesting build output to ${BUILD_OUTPUT_DIR}..."
rm -rf "${BUILD_OUTPUT_DIR}"
mkdir -p "${BUILD_OUTPUT_DIR}/modules"
mkdir -p "${BUILD_OUTPUT_DIR}/bin"
mkdir -p "${BUILD_OUTPUT_DIR}/lib"

PLAT_ROOTFS="${FIRMWARE_SRC_DIR}/rootfs/${TARGET_PLATFORM}"
RPM_BUILDROOT="${FIRMWARE_SRC_DIR}/rpm/${TARGET_PLATFORM}/BUILDROOT"

# Locate all sbin/bin directories in either platform rootfs or BUILDROOT
SBIN_DIRS=$(find "${PLAT_ROOTFS}" "${RPM_BUILDROOT}" -type d \( -name "sbin" -o -name "bin" \) 2>/dev/null)

# --- Userspace Binaries ---
echo "🌾 Harvesting iptables binaries..."
for sbin_dir in ${SBIN_DIRS}; do
    find "${sbin_dir}" -maxdepth 1 \( -name "iptables*" -o -name "ip6tables*" -o -name "xtables-legacy-multi" \) 2>/dev/null \
        -exec cp -vL {} "${BUILD_OUTPUT_DIR}/bin/" \; || true
done

echo "🌾 Harvesting ebtables binary..."
EBT_COMPILED=$(find "${RPM_BUILDROOT}" -name "ebtables" -type f 2>/dev/null | head -n 1)
if [ -n "${EBT_COMPILED}" ] && [ -f "${EBT_COMPILED}" ]; then
    cp -v "${EBT_COMPILED}" "${BUILD_OUTPUT_DIR}/bin/ebtables"
    chmod 755 "${BUILD_OUTPUT_DIR}/bin/ebtables"
else
    for sbin_dir in ${SBIN_DIRS}; do
        find "${sbin_dir}" -maxdepth 1 -name "ebtables*" 2>/dev/null \
            -exec cp -vL {} "${BUILD_OUTPUT_DIR}/bin/" \; || true
    done
fi

# --- Libraries ---
echo "🌾 Harvesting libxtables and IP libraries..."
find "${PLAT_ROOTFS}" "${RPM_BUILDROOT}" -type f \( -name "libxtables.so*" -o -name "libip*.so*" \) 2>/dev/null \
    -exec cp -av {} "${BUILD_OUTPUT_DIR}/lib/" \;
find "${PLAT_ROOTFS}" "${RPM_BUILDROOT}" -type l \( -name "libxtables.so*" -o -name "libip*.so*" \) 2>/dev/null \
    -exec cp -av {} "${BUILD_OUTPUT_DIR}/lib/" \;

# xtables plugins
echo "🌾 Harvesting xtables/ebtables plugins..."
XT_DIRS=$(find "${PLAT_ROOTFS}" "${RPM_BUILDROOT}" -type d \( -name "xtables" -o -name "ebtables" \) 2>/dev/null)
for xtdir in ${XT_DIRS}; do
    if [ -d "${xtdir}" ] && [ "$(ls -A "${xtdir}" 2>/dev/null)" ]; then
        echo "   Copying plugins from ${xtdir}..."
        cp -rv "${xtdir}" "${BUILD_OUTPUT_DIR}/lib/"
    fi
done

echo "✨ Phase 2 completed! Harvested files are ready in ${BUILD_OUTPUT_DIR}:"
ls -lR "${BUILD_OUTPUT_DIR}"
