# Advantech Router — Custom Docker Builder (v3 / v4 / v4i)

A **four-phase build pipeline** that produces a fully self-contained, ready-to-install Advantech Router App (`.tgz`) bundling an up-to-date Docker Engine, Docker Compose CLI plugin, and natively cross-compiled networking tools (`iptables`, `ip6tables`, `ebtables`, `libxtables`) — all built from the router's own firmware GPL source.

Supports **all current Advantech router firmware generations** (v3, v4, v4i) from a single codebase via a central platform configuration file.

---

## Background & Problem

Advantech ships a Docker user-module for their ICR/SmartFlex router lines that bundles an **outdated Docker Engine** (20.10.x). Simply replacing the `dockerd` binary with a modern static build from `download.docker.com` fails at runtime because the underlying host kernel is missing key networking and storage subsystems:

- **Missing kernel modules**: `bridge`, `br_netfilter`, `overlay`, `veth` — required for Docker's virtual network stack
- **Missing userspace firewall tools**: `iptables`, `ebtables` — required for container NAT routing
- **Incompatible runc**: runc 1.3.x (bundled with Docker 29.x) uses `openat2`/`clone3` syscalls unavailable on the Cortex-A8 kernel shipped with firmware 6.6.x
- **containerd content-store on tmpfs**: containerd 2.x defaults to `/var/lib/containerd` which sits on a 50 MB `/var` tmpfs — image pulls fail immediately

- **containerd content-store on tmpfs**: containerd 2.x defaults to `/var/lib/containerd` which sits on a 50 MB `/var` tmpfs — image pulls fail immediately

This toolkit solves all of these problems for every supported platform:

1. **Cross-compiles `iptables` and `ebtables`** for the target architecture from source using LTIB (the Advantech Firmware Build System), driven by the platform-appropriate toolchain
2. **Replaces the bundled runc** with v1.1.13 — the newest version compatible with this kernel (`openat2`/`clone3` not available below 1.1.14). runc is intentionally excluded from UPX compression as UPX breaks its early capability/namespace setup.
3. **Redirects the containerd content-store** to the Docker data-root (SD card or eMMC) via `--root` CLI flag, bypassing the tiny `/var` tmpfs
4. **UPX-compresses all Docker binaries except runc** so the package stays within the router's 246 MB `/tmp` tmpfs during web UI installation
5. **Assembles a patched Router App** that wraps `dockerd` with a startup script that loads any required modules and exports the compiled tools before starting Docker
6. **Verifies the result** in a QEMU-emulated reproduction of the real router firmware userspace — no physical hardware required

---

## Supported Platforms

| Platform | Example Devices | CPU | Arch | Toolchain Prefix | Docker Binary Arch | Compose Arch |
|---|---|---|---|---|---|---|
| **v3** | SR310, ICR-3000, SmartFlex | Cortex-A8 (ARMv7) | 32-bit | `armv7-linux-gnueabi-` | `armhf` | `armv7` |
| **v4** | ICR-3200 | Cortex-A53 (ARMv8) | 64-bit | `aarch64-linux-gnu-` | `aarch64` | `aarch64` |
| **v4i** | ICR-4400 | Cortex-A72 (ARMv8) | 64-bit | `aarch64-linux-gnu-` | `aarch64` | `aarch64` |

Select the target platform by setting `TARGET_PLATFORM` in [`configs/build.env`](configs/build.env) or by passing it as an environment variable to any script.

---

## Architecture

```
┌──────────────────────────────────────────────────────┐
│                    Build Host (x86)                  │
│                                                      │
│  configs/build.env      ← Central platform config   │
│                                                      │
│  scripts/build_all.sh           ← One-shot Phase 1+2+3  │
│                                                      │
│  Phase 1: scripts/01_fetch_sources.sh                │
│    ├── Downloads Advantech Docker module base .tgz   │
│    ├── Downloads Docker Engine static binary         │
│    │   (armhf or aarch64, per TARGET_PLATFORM)       │
│    ├── Downloads Docker Compose plugin               │

│                                                      │
│  Phase 2: scripts/02_patch_and_build.sh              │
│    ├── Extracts firmware GPL source                  │
│    ├── Patches LTIB build system (idempotent)        │
│    ├── Enables Docker kernel options in platform cfg │
│    ├── Selects correct cross-compile toolchain       │
│    │   from build_env/ container (per platform)      │
│    ├── Builds iptables (cross-compile)               │
│    ├── Builds ebtables (cross-compile)               │
│    └── Harvests binaries to build_workspace/         │
│         build_output/{bin,lib}                       │
│                                                      │
│  Phase 3: scripts/03_package_app.sh                  │
│    ├── Extracts Advantech Docker module base         │
│    ├── Injects modern Docker Engine binaries         │
│    ├── Replaces bundled runc with pinned v1.1.13     │
│    ├── Injects Docker Compose plugin                 │
│    ├── Injects iptables, ebtables as 2 real binaries │
│    │   + 12 symlinks (minimized footprint)           │
│    ├── UPX-compresses all binaries (parallel)        │
│    ├── Wraps dockerd with a startup orchestrator     │
│    ├── Patches init script:                          │
│    │   - Compose plugin symlinks                     │
│    │   - containerd --root → data-root/containerd    │
│    └── Repackages as docker-<ver>.<suffix>.tgz       │
│         (e.g. docker-29.5.3.v3.tgz / .v4.tgz)       │
│                                                      │
│  Phase 4: scripts/04_test_emulated.sh                │
│    ├── QEMU binfmt registration (auto)               │
│    ├── Builds emulated firmware container image      │
│    └── Runs 7/7 automated smoke tests                │
└──────────────────────────────────────────────────────┘
                          │
                          ▼ Upload via Advantech Web UI
┌──────────────────────────────────────────────────────┐
│         Advantech Router (ARMv7 / AArch64)           │
│                                                      │
│  /opt/docker/bin/                                    │
│    ├── dockerd          (wrapper script)             │
│    ├── dockerd.real     (Docker 29.x static binary)  │
│    ├── docker-compose   (Compose v2 CLI plugin)      │
│    ├── containerd, runc, docker-proxy, ...           │
│    ├── iptables / ip6tables (natively compiled)      │
│    └── ebtables         (natively compiled)          │
│  /opt/docker/lib/                                    │
│    ├── libxtables.so.12.6.0                          │
│    └── xtables/ (extension plugins)                  │
└──────────────────────────────────────────────────────┘
```

### Kernel Module Status

The Docker-required kernel features are compiled **as built-in** (`=y`) in the firmware's default kernel configuration — they are permanently available without `modprobe`:

| Feature | Config | Status |
|---|---|---|
| Bridge networking | `CONFIG_BRIDGE=y` | Built-in ✅ |
| Bridge netfilter | `CONFIG_BRIDGE_NETFILTER=y` | Built-in ✅ |
| Overlay filesystem | `CONFIG_OVERLAY_FS=y` | Built-in ✅ |
| Virtual Ethernet | `CONFIG_VETH=y` | Built-in ✅ |

---

## Directory Layout

```
advantech-docker-router-app/
├── configs/
│   ├── build.env                # ← Central platform configuration (TARGET_PLATFORM etc.)
│   └── docker-kernel.cfg        # Kernel config fragment enabling Docker features
├── scripts/
│   ├── build_all.sh             # One-shot: runs Phase 1 + 2 + 3 in sequence
│   ├── 01_fetch_sources.sh      # Phase 1: Download all sources and binaries
│   ├── 02_patch_and_build.sh    # Phase 2: Cross-compile tools inside Docker
│   ├── 03_package_app.sh        # Phase 3: Assemble and repackage Router App
│   └── 04_test_emulated.sh      # Phase 4: Emulated testbed smoke tests
├── build_env/
│   └── Dockerfile               # Debian 10 Buster builder container definition
├── testbed/
│   ├── Dockerfile.router-sim    # Generalized emulated firmware container image
│   ├── docker-entrypoint.sh     # Emulated entrypoint (mounts /proc, /sys, /dev/pts)
│   └── test-suite.sh            # 7/7 automated smoke tests (runs inside the container)
├── build_workspace/             # Working directory (auto-created, git-ignored)
│   ├── firmware_src/            # Extracted Advantech firmware GPL source
│   │   └── rootfs/<PLATFORM>/   # Platform-specific router rootfs (for testbed)
│   ├── advantech_base/          # Extracted Advantech Docker module base
│   └── build_output/            # Harvested cross-compiled binaries
│       ├── bin/                 # iptables, ip6tables, ebtables, ...
│       └── lib/                 # libxtables.so*, xtables/
├── output/                      # Final .tgz packages ready for router upload
│   ├── docker-29.5.2.v3.tgz    # Built for v3 (ARMv7)
│   ├── docker-29.5.2.v4.tgz    # Built for v4 (AArch64)
│   └── docker-29.5.2.v4i.tgz   # Built for v4i (AArch64)
├── resources/
│   └── extending-router-functionality-20260423.pdf
└── README.md
```

---

## Prerequisites

### Build Host

- **Docker** with `--privileged` container support (required for LTIB and the testbed)
- **bash**, **tar**, **wget**
- **upx-ucl** — `sudo apt-get install upx-ucl` (required for Phase 3 binary compression)
- ~20 GB free disk space (firmware source + build artifacts)
- Internet access to `download.docker.com`, `github.com`, and `icr.advantech.com`
- **QEMU user-mode static** support (for the testbed — auto-registered from Docker if missing)

> [!NOTE]
> **Fully Automated Downloader**:
> The Advantech firmware GPL source tarball is now **automatically downloaded** by Phase 1 (`scripts/01_fetch_sources.sh`). You do not need to manually download or place any source archive in `build_workspace/`. The source URL is managed centrally inside `configs/build.env`.

---

## Configuration

All platform-specific settings live in a single central file:

**[`configs/build.env`](configs/build.env)**

```bash
# Target Platform (supported: RBv3 | RBv4 | RBv4i)
TARGET_PLATFORM="${TARGET_PLATFORM:-RBv3}"

# Target software versions
TARGET_DOCKER_VERSION="29.5.3"
TARGET_COMPOSE_VERSION="5.1.4"
```

The remaining variables (`TOOLCHAIN_PREFIX`, `DOCKER_ARCH`, `COMPOSE_ARCH`, `FIRMWARE_VERSION_SUFFIX`, etc.) are **automatically derived** from `TARGET_PLATFORM` via a `case` statement.

You can also override `TARGET_PLATFORM` on the command line without editing the file:

```bash
TARGET_PLATFORM=RBv4 bash scripts/build_all.sh
# or individually:
TARGET_PLATFORM=RBv4 bash scripts/01_fetch_sources.sh
TARGET_PLATFORM=RBv4 bash scripts/02_patch_and_build.sh
TARGET_PLATFORM=RBv4 bash scripts/03_package_app.sh
TARGET_PLATFORM=RBv4 bash scripts/04_test_emulated.sh
```

---

## Usage

### One-shot Build (recommended)

```bash
bash scripts/build_all.sh
# or for a specific platform:
TARGET_PLATFORM=RBv4 bash scripts/build_all.sh
```

Runs Phase 1 → 2 → 3 in sequence. Phase 2 (cross-compilation) is automatically skipped if `build_workspace/build_output/` already contains binaries. Pass `--force-rebuild` to re-run it unconditionally.

---

### Step 1 — Fetch all sources and binaries

```bash
bash scripts/01_fetch_sources.sh
# or for a specific platform:
TARGET_PLATFORM=RBv4 bash scripts/01_fetch_sources.sh
```

Downloads and caches in `build_workspace/` (skips if already present):
- Advantech Docker module base (e.g. `docker-20.10.27.v3.tgz`)
- Docker Engine static binary for the target arch (e.g. `docker-29.5.3-armhf.tgz`)
- Docker Compose CLI plugin binary for the target arch (e.g. `docker-compose-5.1.4-armv7`)
- runc v1.1.13 for the target arch (e.g. `runc-1.1.13-armhf`) — replaces the kernel-incompatible bundled version

### Step 2 — Cross-compile networking tools

```bash
bash scripts/02_patch_and_build.sh
```

This step takes **5–15 minutes** on first run. Subsequent runs are fast due to extracted source reuse and idempotent patching.

Internally it:
1. Extracts the firmware GPL source (once)
2. Patches LTIB (the Advantech build system) to bypass interactive host checks
3. Enables Docker kernel features in the platform kernel config
4. Activates `iptables` and `ebtables` packages in the LTIB defconfig
5. Patches all spec files to use the correct cross-compile toolchain prefix
6. Compiles `iptables` and `ebtables` inside the `advantech-docker-builder` container
7. Harvests binaries, libraries, and xtables plugins to `build_workspace/build_output/`

### Step 3 — Package the Router App

```bash
bash scripts/03_package_app.sh
```

Requires `upx-ucl` on the build host (`sudo apt-get install upx-ucl`).

Assembles the final `.tgz` in `output/`, e.g. `output/docker-29.5.3.v3.tgz`. The package includes:
- Modern Docker Engine static binaries (`dockerd.real`, `containerd`, ...) — UPX-compressed
- runc v1.1.13 — kernel-compatible replacement, **not** UPX-compressed
- Docker Compose v2 CLI plugin (`docker-compose`) — UPX-compressed
- Natively compiled `iptables`, `ip6tables`, `ebtables`, `libxtables` for the target arch (minimized: 2 real binaries + 12 symlinks)
- Trojan Horse `dockerd` wrapper (loads kernel modules + sets `LD_LIBRARY_PATH` before exec)
- Patched `init` script:
  - Compose plugin symlinks (`/root/.docker/cli-plugins/`, `/usr/libexec/docker/cli-plugins/`)
  - containerd `--root $DATA_ROOT/containerd` (redirects content-store off the 50 MB `/var` tmpfs)

### Step 4 — Emulated Testbed Verification

Verify the compiled package **without physical hardware** using QEMU user-mode emulation of the real router firmware userspace:

```bash
bash scripts/04_test_emulated.sh
# or for a specific platform:
TARGET_PLATFORM=RBv4 bash scripts/04_test_emulated.sh
```

#### What It Does

1. **Preflight checks**: Verifies Docker CLI, the built package, and the platform rootfs are present. Registers the QEMU binfmt interpreter automatically if missing.
2. **Builds emulated image**: Combines the real firmware rootfs (`rootfs/<PLATFORM>/`) with the compiled binaries and a platform-correct `uname -m` mock.
3. **Runs the 7-test smoke suite** inside the privileged emulated container:

| Test | Description |
|---|---|
| **T1 Architecture** | `uname -m` matches expected pattern (`armv7l` / `aarch64`) |
| **T2 iptables** | Our compiled `iptables` is on PATH at `/opt/docker/bin/` and runnable |
| **T3 ebtables** | Our compiled `ebtables` is on PATH at `/opt/docker/bin/` and runnable |
| **T4 dockerd startup** | `dockerd` boots successfully under VFS storage driver |
| **T5 Docker info** | Engine version reported matches `TARGET_DOCKER_VERSION` |
| **T6 Run container** | Gracefully bypassed (nested namespace clones are restricted under QEMU user-mode) |
| **T7 Docker Compose** | `docker compose version` reports `v2.x` |

*Optional:* Keep the emulated container running for interactive exploration:

```bash
bash scripts/04_test_emulated.sh --keep
docker exec -it router-sim-rbv3 /bin/sh    # adjust platform suffix as needed
```

> [!NOTE]
> **DinD (Docker-in-Docker) Testing in Emulation:**
> Since the automated test suite terminates the background `dockerd` process when the tests finish (to clean up the environment), you must manually start `dockerd` inside your interactive shell session if you want to run `docker ps` or pull containers.
>
> **Option A: Start dockerd manually in the background**
> Inside the container shell (`docker exec -it router-sim-rbv3 /bin/sh`), run:
> ```bash
> mkdir -p /var/run /var/log
> dockerd --iptables=false --storage-driver=vfs --data-root=/opt/docker/root --exec-root=/var/run/docker --pidfile=/var/run/docker.pid >/var/log/dockerd.log 2>&1 &
> ```
> Once started, all docker commands (`docker ps`, `docker run`, `docker compose`) will be fully operational!
> 
> **Option B: Run a fresh, dedicated interactive DinD session**
> Alternatively, you can start a fresh container session where `dockerd` starts automatically in the background, dropping you directly into a functional shell:
> ```bash
> docker run --rm -it --privileged --platform linux/arm/v7 \
>   router-sim-rbv3:latest \
>   /bin/sh -c "mkdir -p /var/run && dockerd --iptables=false --storage-driver=vfs --data-root=/opt/docker/root --exec-root=/var/run/docker >/var/log/dockerd.log 2>&1 & sleep 2 && exec /bin/sh"
> ```

### Step 5 — Install on the Router

Upload the resulting `.tgz` via the Advantech router web UI:

**Administration → User Modules → Upload**

Then enable the Docker module. After enabling, verify:

```bash
docker version
docker compose version
```

---

## Docker Compose Plugin — How It Works on the Router

The `dockerd` wrapper script (`docker/bin/dockerd`) orchestrates startup. The Advantech `init` script injects two additional steps:

**On `start`** — registers the Compose plugin:
```sh
mkdir -p /root/.docker/cli-plugins
ln -sf /opt/docker/bin/docker-compose /root/.docker/cli-plugins/docker-compose
mkdir -p /usr/libexec/docker/cli-plugins
ln -sf /opt/docker/bin/docker-compose /usr/libexec/docker/cli-plugins/docker-compose
```

**On `stop`** — cleans up:
```sh
rm -f /root/.docker/cli-plugins/docker-compose
rm -f /usr/libexec/docker/cli-plugins/docker-compose
```

---

## Source URLs

| Artifact | Source |
|---|---|
| Advantech Docker module | `https://icr.advantech.com/products/software/user-modules/` |
| Docker Engine static binaries | `https://download.docker.com/linux/static/stable/` |
| Docker Compose plugin | `https://github.com/docker/compose/releases` |
| Firmware GPL source | Advantech support / firmware download page |

---

## References

- [Extending Router Functionality (Advantech, 2026)](resources/extending-router-functionality-20260423.pdf)
- [Docker Engine release notes](https://docs.docker.com/engine/release-notes/)
- [Docker Compose release notes](https://github.com/docker/compose/releases)
- [LTIB (Linux Target Image Builder) documentation](https://ltib.org/)
