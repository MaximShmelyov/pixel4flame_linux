#!/bin/sh
# SPDX-License-Identifier: MIT
# Build and verify the u-boot-google-flame package with pmbootstrap.
# Same environment variables as ci/build-kernel.sh.
# Result: $OUT_DIR/u-boot.img (to be flashed with 'fastboot flash boot').
set -e  # also when invoked as 'sh script', where the shebang flag is ignored

root="$(cd "$(dirname "$0")/.." && pwd)"
: "${PMBOOTSTRAP_REF:=3.12.1}"
: "${PMB_DIR:=$HOME/pmbootstrap}"
: "${PMAPORTS_DIR:=$HOME/pmaports-flame}"
: "${PMB_WORK:=$HOME/.local/var/pmbootstrap}"
: "${OUT_DIR:=$root/out}"
export PMB_DIR PMAPORTS_DIR PMB_WORK
pkg=u-boot-google-flame

if [ ! -d "$PMB_DIR/.git" ]; then
	git clone -q --depth 1 --branch "$PMBOOTSTRAP_REF" \
		https://gitlab.postmarketos.org/postmarketOS/pmbootstrap.git "$PMB_DIR"
fi

sh "$root/ci/prepare-pmaports.sh" "$PMAPORTS_DIR"
sh "$root/ci/pmb.sh" build_init
sh "$root/ci/pmb.sh" --details-to-stdout --timeout 3600 \
	build --force --arch aarch64 "$pkg"

OUT_DIR="$OUT_DIR" sh "$root/ci/extract-uboot.sh"
sha256sum "$OUT_DIR/u-boot.img"
echo "u-boot image in $OUT_DIR/u-boot.img"
