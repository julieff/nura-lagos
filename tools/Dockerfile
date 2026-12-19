# Build image for U-Boot (and later the kernel); no host packages or sudo needed.
FROM ubuntu:26.04
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    gcc gcc-aarch64-linux-gnu libc6-dev make bison flex libssl-dev bc \
    python3 python3-dev python3-setuptools python3-pyelftools swig \
    device-tree-compiler mkbootimg libgnutls28-dev uuid-dev git ca-certificates
# Kernel build
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    libelf-dev cpio kmod lz4 xz-utils pahole
