# Advantech Router App — Docker Updater & Repackager

A build-time patching toolkit that takes the official **Advantech Docker Router App** (`.v3.tgz`) and upgrades it in-place with a newer upstream Docker Engine and the **Docker Compose CLI plugin**, producing a ready-to-install `.tgz` package compatible with Advantech routers running firmware ≥ 6.3.2.

---

## Background

Advantech ships a Docker user-module for their router line (ICR-3000 / ICR-4000 series) that bundles a specific, often outdated version of Docker Engine. The module is distributed as a self-contained `.tgz` archive that the router's package manager extracts under `/opt/docker/`.

Because Advantech only releases new module versions infrequently, this script bridges the gap: it downloads the current upstream Docker static binary and the Docker Compose plugin binary, transplants them into the original module structure, patches the embedded `init` script so the Compose CLI plugin is correctly registered at startup, and re-archives the result with root-owned metadata — exactly as Advantech's own toolchain would produce it.

---

## Directory Layout

```
advantech-docker-router-app/
├── patch.sh                  # Main build & patch script
├── build_workspace/          # Working directory (auto-created)
│   ├── advantech_base/       # Extracted original Advantech module
│   ├── docker_new/           # Extracted upstream Docker binaries
│   ├── docker-20.10.27.v3.tgz          # Cached Advantech base package
│   ├── docker-<VERSION>.tgz            # Cached upstream Docker archive
│   └── docker-compose-<VER>-<ARCH>     # Cached Compose binary
├── output/                   # Final patched .tgz ready for upload
│   └── docker-<VERSION>.v3.tgz
└── resources/
    └── extending-router-functionality-20260423.pdf  # Advantech reference doc
```

---

## Mode of Operation

`patch.sh` performs the following steps in order:

| Step | Action |
|------|--------|
| **1. Download** | Fetches the Advantech base module (cached), the upstream Docker static binary archive, and the Docker Compose binary (all cached on subsequent runs). |
| **2. Extract** | Unpacks both tarballs into `build_workspace/`. |
| **3. Read metadata** | Reads the version string from `etc/version` inside the extracted module (DOS line-ending safe). |
| **4. Patch binaries** | Replaces `dockerd`, `docker`, `containerd`, `containerd-shim-runc-v2`, `runc`, `docker-init`, `docker-proxy` with their upstream counterparts. Copies `docker-compose` into `bin/`. |
| **5. Update metadata** | Writes the new Docker version string to `etc/version` and updates `etc/description` accordingly. |
| **5b. Patch init script** | Uses an embedded Python snippet to (a) redirect `DATA_ROOT` from `/opt/docker_root` to `/opt/docker/root`, (b) inject an unconditional `mkdir -p "$DATA_ROOT"` before containerd starts to guarantee the directory exists, (c) inject Compose CLI plugin symlink setup into `init start`, and (d) the corresponding cleanup into `init stop`. All patches are idempotent. |
| **5c. Patch config files** | Uses `sed` to replace `/opt/docker_root` → `/opt/docker/root` in `etc/defaults` (the persistent settings template) and `etc/containerd.toml` (containerd opt path). |
| **6. Repackage** | Re-creates the `.tgz` with `--owner=0 --group=0 --numeric-owner` to enforce `root:root` ownership, which is required by the Advantech package manager. |

> **Caching:** All downloads are skipped if the target file already exists in `build_workspace/`. Delete the cached files to force a fresh download.

---

## Configuration

All version and architecture parameters are defined at the top of `patch.sh`:

```bash
TARGET_DOCKER_VERSION="29.5.2"      # Upstream Docker Engine version to embed
TARGET_COMPOSE_VERSION="2.32.4"     # Docker Compose plugin version to embed
DOCKER_ARCH="armhf"                 # Docker binary arch: armhf | aarch64 | x86_64
COMPOSE_ARCH="armv7"                # Compose binary arch: armv7 | aarch64 | x86_64
```

### Architecture reference

| Router generation | CPU | `DOCKER_ARCH` | `COMPOSE_ARCH` |
|---|---|---|---|
| v3 (ICR-3000, SmartFlex) | Cortex-A8 (ARMv7, 32-bit) | `armhf` | `armv7` |
| v4 / v4i (ICR-4000) | Cortex-A53/A72 (ARMv8, 64-bit) | `aarch64` | `aarch64` |
| x86-based | x86_64 | `x86_64` | `x86_64` |

---

## Usage

### Prerequisites

- `bash`, `wget`, `tar`, `sed`, `python3` available on the build host (standard Linux)
- Internet access to `download.docker.com` and `github.com/docker/compose`

### Run

```bash
git clone <this-repo>
cd advantech-docker-router-app
bash patch.sh
```

The patched module is written to `output/docker-<VERSION>.v3.tgz`.

### Install on the Router

Upload the resulting `.tgz` via the Advantech router web UI under  
**Administration → User Modules → Upload** and then enable the Docker module.

After enabling, verify that Docker Compose is available:

```bash
docker compose version
```

---

## Docker Compose Plugin — How It Works on the Router

The Advantech `init` script (at `/opt/docker/etc/init`) manages the full Docker lifecycle. The patch injects two additional steps:

**On `start`** — before the Docker group is created:
```sh
mkdir -p /root/.docker/cli-plugins
ln -sf /opt/docker/bin/docker-compose /root/.docker/cli-plugins/docker-compose
mkdir -p /usr/libexec/docker/cli-plugins
ln -sf /opt/docker/bin/docker-compose /usr/libexec/docker/cli-plugins/docker-compose
```

**On `stop`** — before the network interface is shut down:
```sh
rm -f /root/.docker/cli-plugins/docker-compose
rm -f /usr/libexec/docker/cli-plugins/docker-compose
```

This means `docker compose` (the modern v2 sub-command syntax) works out of the box for all users on the router.

---

## Source URLs

| Artifact | Source |
|---|---|
| Advantech Docker module | `https://icr.advantech.com/products/software/user-modules/` |
| Docker Engine static binaries | `https://download.docker.com/linux/static/stable/` |
| Docker Compose plugin | `https://github.com/docker/compose/releases` |

---

## References

- [Extending Router Functionality (Advantech, 2026)](resources/extending-router-functionality-20260423.pdf)
- [Docker Engine release notes](https://docs.docker.com/engine/release-notes/)
- [Docker Compose release notes](https://github.com/docker/compose/releases)
