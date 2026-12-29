#!/usr/bin/env bash
# Assert that a gzip kernel fits the 64 MiB U-Boot unpacks it into.
# Usage: check-kernel-size.sh <Image.gz>
set -uo pipefail

kernel=${1:?usage: check-kernel-size.sh <Image.gz>}
[ "$(head -c 2 "$kernel" 2>/dev/null | od -An -tx1 | tr -d ' ')" = 1f8b ] || {
    echo "FAIL: the kernel is missing or not gzip (U-Boot's limit is 64 MiB of gzip Image)" >&2
    exit 1
}

# image_size from the arm64 header.
need=$(gzip -dc "$kernel" | head -c 24 | od -An -tu8 -j16 -N8 | tr -d ' ')
[ "${need:-0}" -gt 0 ] && [ "$need" -le $((64 * 1024 * 1024)) ] || {
    echo "FAIL: kernel needs ${need:-?} bytes, over U-Boot's 64 MiB" >&2
    exit 1
}
