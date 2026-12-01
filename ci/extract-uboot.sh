#!/bin/sh
# SPDX-License-Identifier: MIT
# Copy u-boot.img and its config out of the built u-boot-google-flame apk
# into $OUT_DIR and verify the boot image. Env as ci/build-kernel.sh.
set -e  # also when invoked as 'sh script', where the shebang flag is ignored

root="$(cd "$(dirname "$0")/.." && pwd)"
: "${PMAPORTS_DIR:?}" "${PMB_WORK:?}" "${OUT_DIR:?}"
pkg=u-boot-google-flame

channel="$(sed -n 's/^channel=//p' "$PMAPORTS_DIR/pmaports.cfg")"
apkbuild="$PMAPORTS_DIR/device/testing/$pkg/APKBUILD"
ver="$(sed -n 's/^pkgver=//p' "$apkbuild")-r$(sed -n 's/^pkgrel=//p' "$apkbuild")"
apk="$PMB_WORK/packages/$channel/aarch64/$pkg-$ver.apk"
[ -f "$apk" ] || { echo "error: $apk not found" >&2; exit 1; }
echo "apk: $apk"

tmp="$(mktemp -d)"
tar -xzif "$apk" -C "$tmp" 2>/dev/null || true
mkdir -p "$OUT_DIR"
cp "$tmp/usr/share/u-boot/google-flame/u-boot.img" "$OUT_DIR/u-boot.img"
cp "$tmp/usr/share/u-boot/google-flame/config" "$OUT_DIR/u-boot.config"
rm -rf "$tmp"

python3 -I "$root/ci/verify-uboot.py" "$OUT_DIR/u-boot.img"

# Lab image (RAM boot only, U-Boot fastboot first), when the subpackage exists
lab="$PMB_WORK/packages/$channel/aarch64/$pkg-lab-$ver.apk"
if [ -f "$lab" ]; then
	tmp="$(mktemp -d)"
	tar -xzif "$lab" -C "$tmp" 2>/dev/null || true
	cp "$tmp/usr/share/u-boot/google-flame/u-boot-lab.img" "$OUT_DIR/u-boot-lab.img"
	cp "$tmp/usr/share/u-boot/google-flame/config-lab" "$OUT_DIR/u-boot-lab.config"
	rm -rf "$tmp"
	python3 -I "$root/ci/verify-uboot.py" "$OUT_DIR/u-boot-lab.img"
fi
