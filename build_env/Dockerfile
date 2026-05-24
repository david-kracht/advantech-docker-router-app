FROM debian:12-slim

# Prevent interactive prompts during package installation
ENV DEBIAN_FRONTEND=noninteractive

# Enable i386 multiarch (LTIB toolchains are often 32-bit x86 binaries)
RUN dpkg --add-architecture i386

# Install development packages, Perl, modern CMake, and 32-bit support libraries
RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential \
    bison \
    flex \
    gettext \
    libncurses5-dev \
    libncurses6 \
    libssl-dev \
    libgmp-dev \
    libmpfr-dev \
    libmpc-dev \
    perl \
    wget \
    curl \
    rsync \
    ccache \
    bc \
    cpio \
    sudo \
    rpm \
    file \
    net-tools \
    sysstat \
    ca-certificates \
    git \
    libxml-parser-perl \
    cmake \
    libzstd-dev \
    zlib1g-dev \
    libbz2-dev \
    libnfnetlink-dev \
    pkg-config \
    tcl \
    autoconf \
    automake \
    libtool \
    libtool-bin \
    fakeroot \
    e2fsprogs \
    mtd-utils \
    squashfs-tools \
    genext2fs \
    u-boot-tools \
    python3 \
    gawk \
    texinfo \
    # 32-bit compatibility libraries for the toolchain
    libc6:i386 \
    libncurses5:i386 \
    libncurses6:i386 \
    libstdc++6:i386 \
    zlib1g:i386 \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

# Install Python 2.7 manually (removed from Debian 12 Bookworm)
# Add Bullseye main repo temporarily to install Python 2.7 and its dependencies
RUN echo "deb http://deb.debian.org/debian bullseye main" > /etc/apt/sources.list.d/bullseye.list && \
    apt-get update && apt-get install -y --no-install-recommends \
    python2.7 \
    python2.7-minimal \
    libpython2.7-stdlib \
    libpython2.7-minimal \
    mime-support \
    && rm -f /etc/apt/sources.list.d/bullseye.list \
    && apt-get update \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

# Symlink python to python2
RUN ln -sf /usr/bin/python2.7 /usr/bin/python && \
    ln -sf /usr/bin/python2.7 /usr/bin/python2

# LTIB refuses to run as root. Create a non-root 'builder' user.
RUN useradd -m -s /bin/bash builder && \
    echo "builder ALL=(ALL) NOPASSWD: ALL" >> /etc/sudoers

# Create /opt/ltib/pkgs, /opt/ltib/usr/bin and symlink container's native rpmbuild / wrap rpm to satisfy LTIB checks
RUN mkdir -p /opt/ltib/pkgs /opt/ltib/usr/bin && \
    echo '#!/bin/bash\n\
exec /usr/bin/rpmbuild --define "buildroot %{_topdir}/BUILDROOT/%{name}-%{version}-%{release}.arm" "$@"' > /opt/ltib/usr/bin/rpmbuild && \
    chmod +x /opt/ltib/usr/bin/rpmbuild && \
    echo '#!/bin/bash\n\
ROOT_DIR=""\n\
is_dev=0\n\
for arg in "$@"; do\n\
    if [[ "$arg" == --root=* ]]; then\n\
        ROOT_DIR="${arg#*=}"\n\
    fi\n\
    if [[ "$arg" == *dev-1.1-1.arm.rpm* ]] || [[ "$arg" == "dev" ]]; then\n\
        is_dev=1\n\
    fi\n\
done\n\
for ((i=1; i<=$#; i++)); do\n\
    if [[ "${!i}" == "--root" ]]; then\n\
        next_idx=$((i+1))\n\
        ROOT_DIR="${!next_idx}"\n\
    fi\n\
done\n\
if [ "$is_dev" -eq 1 ]; then\n\
    echo "=== RPM Wrapper: Bypassing dev package to avoid bind mount mknod failure ==="\n\
    exit 0\n\
fi\n\
if [ -n "$ROOT_DIR" ]; then\n\
    mkdir -p "$ROOT_DIR/dev"\n\
fi\n\
exec /usr/bin/rpm "$@"' > /opt/ltib/usr/bin/rpm && \
    chmod +x /opt/ltib/usr/bin/rpm && \
    chown -R builder:builder /opt/ltib

# Symlink mkfs.jffs2 to /usr/bin so it is in LTIB's restricted path
RUN ln -sf /usr/sbin/mkfs.jffs2 /usr/bin/mkfs.jffs2

# Set the working directory inside the container
WORKDIR /home/builder/workspace

# Switch to the builder user
USER builder
