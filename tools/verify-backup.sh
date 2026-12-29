#!/usr/bin/env bash
# Check a phone backup made by backup.sh. Usage: verify-backup.sh [backup-dir]
set -euo pipefail

dir=${1:-"$(dirname "$0")/../backup"}
[ -s "$dir/partitions.txt" ] && [ -s "$dir/SHA256SUMS" ] || {
    echo "no backup in $dir" >&2
    exit 1
}

[ -f "$dir/complete" ] || {
    echo "$dir was not finished" >&2
    exit 1
}

cd "$dir"
fail=0
while read -r name size; do
    if [ ! -f "$name.img" ]; then
        echo "MISSING $name.img" >&2
        fail=1
    elif [ "$(stat -c %s "$name.img")" != "$size" ]; then
        echo "WRONG SIZE $name.img: $(stat -c %s "$name.img"), phone has $size" >&2
        fail=1
    fi
    grep -q "  $name.img\$" SHA256SUMS || {
        echo "NO CHECKSUM $name.img" >&2
        fail=1
    }
done <partitions.txt
sha256sum -c SHA256SUMS || fail=1
exit $fail
