#!/bin/sh
# SPDX-License-Identifier: MIT
# Build one overlay package with pmbootstrap and copy the apk to $OUT_DIR.
# Usage: ci/build-package.sh <pkgname>   (env as ci/build-kernel.sh)
set -e  # also when invoked as 'sh script', where the shebang flag is ignored

pkg="${1:?usage: $0 <pkgname>}"
root="$(cd "$(dirname "$0")/.." && pwd)"
: "${PMB_DIR:=$HOME/pmbootstrap}"
: "${PMAPORTS_DIR:=$HOME/pmaports-flame}"
: "${PMB_WORK:=$HOME/.local/var/pmbootstrap}"
: "${OUT_DIR:=$root/out}"
export PMB_DIR PMAPORTS_DIR PMB_WORK

sh "$root/ci/prepare-pmaports.sh" "$PMAPORTS_DIR"
sh "$root/ci/pmb.sh" build --force --arch aarch64 "$pkg"

apkbuild="$(find "$PMAPORTS_DIR" -path "*/$pkg/APKBUILD" | head -n 1)"
channel="$(sed -n 's/^channel=//p' "$PMAPORTS_DIR/pmaports.cfg")"
ver="$(sed -n 's/^pkgver=//p' "$apkbuild")-r$(sed -n 's/^pkgrel=//p' "$apkbuild")"
arch="$(sed -n 's/^arch="\{0,1\}\([a-z0-9_]*\).*/\1/p' "$apkbuild")"
[ "$arch" = noarch ] && dir=aarch64 || dir="$arch"
apk="$PMB_WORK/packages/$channel/$dir/$pkg-$ver.apk"
[ -f "$apk" ] || { echo "error: $apk not found" >&2; exit 1; }
mkdir -p "$OUT_DIR"
cp "$apk" "$OUT_DIR/"
echo "built: $OUT_DIR/$pkg-$ver.apk"
