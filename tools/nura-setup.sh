#!/usr/bin/env bash
# Once per computer: what pmbootstrap needs. Asks for your sudo password.
set -euo pipefail
cd "$(dirname "$0")/.."
[ "$(id -u)" != 0 ] || {
    echo "run this as yourself; it calls sudo where needed" >&2
    exit 1
}

# qemu-user-binfmt runs the phone's arm64 programs during the build; kpartx opens images.
sudo apt-get install -y qemu-user-binfmt kpartx
venv=work/pmbootstrap-venv

# 3.13.1 is the first version that reads Alpine's package index since apk splits
# long "provides" lists over several lines.
version=3.13.1
[ "$($venv/bin/pmbootstrap --version 2>/dev/null)" = $version ] || {
    python3 -m venv $venv
    $venv/bin/pip install -q git+https://gitlab.nura.eco/nura/pmbootstrap.git@$version
}

echo "ready: now run tools/nura-build.sh"
