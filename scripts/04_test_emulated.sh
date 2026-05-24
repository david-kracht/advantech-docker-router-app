#!/bin/bash
# ==============================================================================
# 04_test_emulated.sh - Generalized Emulated Firmware Testbed Controller
# ==============================================================================
set -e

# ANSI escape codes for beautiful output
GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# --- Sourcing Configuration ---
CONFIG_FILE="configs/build.env"
if [ -f "${CONFIG_FILE}" ]; then
    source "${CONFIG_FILE}"
else
    echo "❌ Error: Central configuration file ${CONFIG_FILE} not found!"
    exit 1
fi

echo -e "${BLUE}🚀 ======================================================================${NC}"
echo -e "${BLUE}🚀 Advantech Emulated Testbed Controller for Platform: ${TARGET_PLATFORM}${NC}"
echo -e "${BLUE}🚀 ======================================================================${NC}"

# Parse flags
KEEP_CONTAINER=false
for arg in "$@"; do
    if [ "$arg" = "--keep" ]; then
        KEEP_CONTAINER=true
    fi
done

# --- PREFLIGHT CHECKS ---
echo -e "🔍 Running preflight checks..."

# 1. Check if docker is installed on the host
if ! command -v docker >/dev/null 2>&1; then
    echo -e "  [${RED}✗${NC}] Docker is not installed on the host. Please install Docker first."
    exit 1
fi
echo -e "  [${GREEN}✓${NC}] Docker host CLI is available."

# 2. Check if the modern Docker package exists
PACKAGE_PATH="output/docker-${TARGET_DOCKER_VERSION}.${FIRMWARE_VERSION_SUFFIX}.tgz"
if [ ! -f "$PACKAGE_PATH" ]; then
    echo -e "  [${RED}✗${NC}] Packaged user-module not found at $PACKAGE_PATH."
    echo -e "      Please run 'scripts/03_package_app.sh' first to build the package."
    exit 1
fi
echo -e "  [${GREEN}✓${NC}] Found packaged user-module: $PACKAGE_PATH ($(du -h $PACKAGE_PATH | cut -f1))"

# 3. Check if the router rootfs exists
ROOTFS_PATH="build_workspace/firmware_src/rootfs/${TARGET_PLATFORM}"
if [ ! -d "$ROOTFS_PATH" ]; then
    echo -e "  [${RED}✗${NC}] Real router rootfs not found at $ROOTFS_PATH."
    echo -e "      Please ensure you have built or placed the GPL rootfs there."
    exit 1
fi
echo -e "  [${GREEN}✓${NC}] Found router rootfs base."

# 4. Check/register QEMU binfmt interpreter
# If platform is RBv3, we require arm; if RBv4/RBv4i, we require aarch64
if [ "${DOCKER_ARCH}" = "armhf" ]; then
    QEMU_INTERPRETER="qemu-arm"
else
    QEMU_INTERPRETER="qemu-aarch64"
fi

echo -e "🔍 Verifying QEMU ${QEMU_INTERPRETER} binfmt registration..."
if [ ! -f "/proc/sys/fs/binfmt_misc/${QEMU_INTERPRETER}" ]; then
    echo -e "  [${YELLOW}!${NC}] QEMU ${QEMU_INTERPRETER} interpreter not registered. Registering via multiarch/qemu-user-static..."
    if ! docker run --rm --privileged multiarch/qemu-user-static --reset -p yes; then
        echo -e "  [${RED}✗${NC}] Failed to register QEMU binfmt interpreter."
        exit 1
    fi
fi
echo -e "  [${GREEN}✓${NC}] QEMU binfmt interpreter is registered."

# --- BUILD THE SIMULATED IMAGE ---
# Image and container names are derived from TARGET_PLATFORM (lowercased)
# so multiple platforms can coexist in the local Docker image store.
PLATFORM_LOWER=$(echo "${TARGET_PLATFORM}" | tr '[:upper:]' '[:lower:]')
IMAGE_TAG="router-sim-${PLATFORM_LOWER}:latest"
echo -e "\n🛠️  Building simulated firmware image: $IMAGE_TAG..."
docker build --platform linux/${DOCKER_ARCH} \
    --build-arg TARGET_PLATFORM=${TARGET_PLATFORM} \
    --build-arg TARGET_DOCKER_VERSION=${TARGET_DOCKER_VERSION} \
    --build-arg FIRMWARE_VERSION_SUFFIX=${FIRMWARE_VERSION_SUFFIX} \
    --build-arg UNAME_ARCH=${UNAME_ARCH} \
    -f testbed/Dockerfile.router-sim -t $IMAGE_TAG .

# --- RUN SMOKE TESTS ---
CONTAINER_NAME="router-sim-${PLATFORM_LOWER}"
echo -e "\n🏃 Starting emulated container and running smoke tests..."

# Ensure no existing container with the same name is running
docker rm -f $CONTAINER_NAME >/dev/null 2>&1 || true

# Prepare test execution parameters
TEST_PARAMS=(
    -e EXPECTED_ARCHS="${EXPECTED_ARCHS}"
    -e TARGET_DOCKER_VERSION="${TARGET_DOCKER_VERSION}"
)

if [ "$KEEP_CONTAINER" = "true" ]; then
    echo -e "ℹ️  --keep flag is enabled. Container will remain running."
    
    # Start container in background
    docker run -d --privileged --name $CONTAINER_NAME --platform linux/${DOCKER_ARCH} "${TEST_PARAMS[@]}" $IMAGE_TAG tail -f /dev/null
    
    # Run test suite inside the container
    docker exec -it $CONTAINER_NAME /test-suite.sh
    TEST_EXIT_CODE=$?
    
    if [ $TEST_EXIT_CODE -eq 0 ]; then
        echo -e "\n${GREEN}🎉 Tests passed! You can explore the running container using:${NC}"
        echo -e "   ${BLUE}docker exec -it $CONTAINER_NAME /bin/sh${NC}\n"
    else
        echo -e "\n${RED}💥 Tests failed! You can inspect the container using:${NC}"
        echo -e "   ${BLUE}docker exec -it $CONTAINER_NAME /bin/sh${NC}\n"
    fi
else
    # Run container, execute test suite, and clean up automatically
    docker run --rm --privileged --name $CONTAINER_NAME --platform linux/${DOCKER_ARCH} "${TEST_PARAMS[@]}" $IMAGE_TAG /test-suite.sh
    TEST_EXIT_CODE=$?
fi

exit $TEST_EXIT_CODE
