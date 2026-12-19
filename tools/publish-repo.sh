#!/usr/bin/env bash
# Publish the built packages as the gh-pages branch: one commit with no history,
# force-pushed, so that old binaries do not pile up in the repository.
# Usage: publish-repo.sh [packages-directory] [remote]
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
src=${1:-$root/work/nura/packages}
remote=${2:-$(git -C "$root" remote get-url origin)}
pub=${PUB:-$root/aports/motorola-lagos-repo/nura-lagos.rsa.pub}
die() { echo "not publishing: $*" >&2; exit 1; }

[ -f "$src/edge/aarch64/APKINDEX.tar.gz" ] || die "no $src/edge/aarch64/APKINDEX.tar.gz"
key=$(find "$src" -type f -name '*.rsa' -print -quit)
[ -n "$key" ] || key=$(grep -rlI -e '-----BEGIN [A-Z ]*PRIVATE KEY-----' "$src" | head -n 1 || true)
[ -z "$key" ] || die "$key looks like a private key"
big=$(find "$src" -type f -size +102400k -print -quit)
[ -z "$big" ] || die "$big is over 100 MB, which GitHub rejects"

t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
# A kernel U-Boot cannot hold would stop an updated phone from booting.
for apk in "$src"/edge/aarch64/linux-*.apk; do
    [ -e "$apk" ] || continue
    # An apk is several gzip streams of tar, hence --ignore-zeros.
    tar -xzOf "$apk" --ignore-zeros boot/vmlinuz > "$t/vmlinuz" 2>/dev/null || true
    "$root/tools/check-kernel-size.sh" "$t/vmlinuz" || die "$apk does not fit U-Boot's 64 MiB"
done
# abuild puts the signature in a first gzip stream; it signs the bytes after it.
python3 -I - "$src/edge/aarch64/APKINDEX.tar.gz" "$pub" "$t" <<'PY' || die "the package index is not signed by our key"
import io, pathlib, subprocess, sys, tarfile, zlib
index, pub, out = sys.argv[1], sys.argv[2], pathlib.Path(sys.argv[3])
first = zlib.decompressobj(31)
head = first.decompress(pathlib.Path(index).read_bytes())
member = tarfile.open(fileobj=io.BytesIO(head)).next()
digest = {"RSA": "sha1", "RSA256": "sha256", "RSA512": "sha512"}[member.name.split(".")[2]]
(out / "sig").write_bytes(head[member.offset_data:member.offset_data + member.size])
(out / "body").write_bytes(first.unused_data)
sys.exit(subprocess.run(["openssl", "dgst", "-" + digest, "-verify", pub, "-signature",
                         out / "sig", out / "body"], stdout=subprocess.DEVNULL).returncode)
PY

mkdir "$t/site"
cp -r "$src/edge" "$t/site/"
touch "$t/site/.nojekyll"
export GIT_AUTHOR_NAME=julieff GIT_AUTHOR_EMAIL=julieff@users.noreply.github.com
export GIT_COMMITTER_NAME=julieff GIT_COMMITTER_EMAIL=julieff@users.noreply.github.com
git -C "$t/site" init -q -b gh-pages
git -C "$t/site" add -A
git -C "$t/site" -c commit.gpgsign=false commit -qm "Package repository"
git -C "$t/site" push -qf "$remote" gh-pages
echo "published $src to $remote (gh-pages)"
