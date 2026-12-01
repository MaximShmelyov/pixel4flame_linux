#!/bin/sh
# SPDX-License-Identifier: MIT
# Build and verify the forked kernel package with pmbootstrap.
# Same steps locally (WSL) and in GitHub Actions.
#
# Env (defaults suit a local WSL build):
#   PMBOOTSTRAP_REF  pmbootstrap tag to use            (3.12.1)
#   PMB_DIR          pmbootstrap checkout              ($HOME/pmbootstrap)
#   PMAPORTS_DIR     pmaports checkout + overlay       ($HOME/pmaports-flame)
#   PMB_WORK         pmbootstrap work dir (ext4!)      ($HOME/.local/var/pmbootstrap)
#   OUT_DIR          verified artifacts                (<repo>/out)
#   PMB_CCACHE       1 = use ccache, 0 = --no-ccache   (1)
set -e  # also when invoked as 'sh script', where the shebang flag is ignored

root="$(cd "$(dirname "$0")/.." && pwd)"
: "${PMBOOTSTRAP_REF:=3.12.1}"
: "${PMB_DIR:=$HOME/pmbootstrap}"
: "${PMAPORTS_DIR:=$HOME/pmaports-flame}"
: "${PMB_WORK:=$HOME/.local/var/pmbootstrap}"
: "${OUT_DIR:=$root/out}"
: "${PMB_CCACHE:=1}"
export PMB_DIR PMAPORTS_DIR PMB_WORK
pkg=linux-postmarketos-qcom-sm8150

if [ ! -d "$PMB_DIR/.git" ]; then
	git clone -q --depth 1 --branch "$PMBOOTSTRAP_REF" \
		https://gitlab.postmarketos.org/postmarketOS/pmbootstrap.git "$PMB_DIR"
fi
echo "pmbootstrap: $(git -C "$PMB_DIR" describe --tags --always)"

sh "$root/ci/prepare-pmaports.sh" "$PMAPORTS_DIR"

ccache_flag=""
[ "$PMB_CCACHE" = 1 ] || ccache_flag="--no-ccache"

sh "$root/ci/pmb.sh" build_init
# shellcheck disable=SC2086
sh "$root/ci/pmb.sh" --details-to-stdout $ccache_flag --timeout 3600 \
	build --force --arch aarch64 "$pkg"

# Exact package for this channel and APKBUILD version, never a stale one
channel="$(sed -n 's/^channel=//p' "$PMAPORTS_DIR/pmaports.cfg")"
apkbuild="$PMAPORTS_DIR/device/testing/$pkg/APKBUILD"
ver="$(sed -n 's/^pkgver=//p' "$apkbuild")-r$(sed -n 's/^pkgrel=//p' "$apkbuild")"
apk="$PMB_WORK/packages/$channel/aarch64/$pkg-$ver.apk"
[ -f "$apk" ] || { echo "error: $apk not found" >&2; exit 1; }
echo "apk: $apk"
sh "$root/ci/verify-kernel.sh" "$apk" "$OUT_DIR"
cp "$apk" "$OUT_DIR/"
echo "artifacts in $OUT_DIR"
