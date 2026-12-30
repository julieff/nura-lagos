#!/usr/bin/env bash
# Build our ModemManager on the PC and test it against an imitation modem, in a
# container without a network. Usage: test-modemmanager.sh [CASE]...
# The source is work/modemmanager/tree: the version named in the package with
# our patch (see aports/motorola-lagos-modemmanager).
set -euo pipefail
cd "$(dirname "$0")/../.."
docker image inspect lagos-modemmanager >/dev/null 2>&1 ||
    docker build -t lagos-modemmanager - <tools/dev/Dockerfile.modemmanager >&2
docker run --rm --network none --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$PWD:/src" -w /src/work/modemmanager \
    lagos-modemmanager bash -ec '
    others=$(sed -n "s/^option(.\(plugin_[a-z0-9_]*\).*/-D\1=disabled/p" tree/meson_options.txt |
        grep -vE "plugin_(generic|mtk_ccci)=")
    [ -f build/build.ninja ] || meson setup build tree -Dbuiltin_plugins=true -Dmbim=false -Dqmi=false \
        -Dqrtr=false -Dudevdir=/usr/lib/udev -Dsystemdsystemunitdir=/usr/lib/systemd/system \
        -Dintrospection=false -Dman=false -Dbash_completion=false -Dsystemd_journal=false \
        -Dexamples=false $others
    ninja -C build' >work/modemmanager/build.log 2>&1 || {
    grep -E 'error|ERROR' work/modemmanager/build.log | head -20 >&2
    echo "the build failed: work/modemmanager/build.log" >&2
    exit 1
}
# Root in the container only, to make dummy network interfaces in there.
exec docker run --rm --network none --cap-add NET_ADMIN -v "$PWD:/src:ro" -w /src lagos-modemmanager \
    python3 -B tools/dev/test-modemmanager.py work/modemmanager/build/src/ModemManager "$@"
