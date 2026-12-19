#!/usr/bin/env bash
# The README's "build your own" steps: delete our public key, change the
# address, run nura-key.sh. The repository package must then pass abuild's
# checksums.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
mkdir -p "$t/tools" "$t/aports"
cp "$here/tools/nura-key.sh" "$t/tools/"
cp -r "$here/aports/motorola-lagos-repo" "$t/aports/"
a=$t/aports/motorola-lagos-repo
rm "$a/nura-lagos.rsa.pub"
echo https://example.invalid/repo/edge > "$a/motorola-lagos.list"
"$t/tools/nura-key.sh" >/dev/null
(cd "$a" && sed -n '/^sha512sums="/,/^"/p' APKBUILD | sed '1d;$d' | sha512sum -c --quiet) ||
    { echo "FAIL: the APKBUILD checksums do not match the new key and address" >&2; exit 1; }
echo "PASS: nura-key"
