#!/usr/bin/env bash
# Once per computer: what pmbootstrap needs. Asks for your sudo password.
set -euo pipefail
cd "$(dirname "$0")/.."
[ "$(id -u)" != 0 ] || { echo "run this as yourself; it calls sudo where needed" >&2; exit 1; }
# qemu-user-binfmt runs the phone's arm64 programs during the build; kpartx opens images.
sudo apt-get install -y qemu-user-binfmt kpartx
venv=work/pmbootstrap-venv
[ -x $venv/bin/pmbootstrap ] || {
    python3 -m venv $venv
    $venv/bin/pip install -q git+https://gitlab.postmarketos.org/postmarketOS/pmbootstrap.git@3.11.1
}
echo "ready: now run tools/nura-build.sh"
