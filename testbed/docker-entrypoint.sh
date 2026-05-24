#!/bin/sh
# ==============================================================================
# docker-entrypoint.sh - Entrypoint for simulated firmware container
# ==============================================================================
set -e

# Mount devpts if not already mounted (required for pseudo-terminals)
if [ ! -d /dev/pts ]; then
    mkdir -p /dev/pts
fi
if ! grep -q " /dev/pts " /proc/mounts; then
    mount -t devpts devpts /dev/pts || true
fi

# Set up required environment
export PATH=/opt/docker/bin:$PATH
export LD_LIBRARY_PATH=/opt/docker/lib:$LD_LIBRARY_PATH

# Log the action
echo "[Entrypoint] Starting simulated firmware environment..."

# If command is passed, run it, otherwise run default shell
if [ $# -eq 0 ]; then
    exec /bin/sh
else
    exec "$@"
fi
