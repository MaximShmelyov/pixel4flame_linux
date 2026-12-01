#!/bin/sh
# SPDX-License-Identifier: MIT
# Collect the release artifacts after ci/build-*.sh into $DIST_DIR:
#   repo/<channel>/aarch64/   signed apk repository (packages + APKINDEX)
#   keys/                     public key that signed it
#   u-boot.img                flash to the boot partition
#   google-flame.img.xz       the generic image, flash to userdata (when built)
#   image-manifest.txt        every package in the image, with its version
#   kernel/                   config, flame DTB
#   sources/                  kernel and U-Boot source tarballs, this repo
#   SOURCES.md, SHA256SUMS
# Env: PMB_WORK, PMAPORTS_DIR, OUT_DIR (from the build scripts), DIST_DIR.
set -eu

root="$(cd "$(dirname "$0")/.." && pwd)"
: "${PMB_WORK:?}" "${PMAPORTS_DIR:?}" "${OUT_DIR:?}" "${DIST_DIR:?}"
channel="$(sed -n 's/^channel=//p' "$PMAPORTS_DIR/pmaports.cfg")"
src="$PMB_WORK/packages/$channel/aarch64"
[ -f "$src/APKINDEX.tar.gz" ] || { echo "error: no APKINDEX in $src" >&2; exit 1; }

rm -rf "$DIST_DIR"
mkdir -p "$DIST_DIR/repo/$channel/aarch64" "$DIST_DIR/keys" "$DIST_DIR/kernel" "$DIST_DIR/sources"
cp "$src"/*.apk "$src/APKINDEX.tar.gz" "$DIST_DIR/repo/$channel/aarch64/"
for k in "$PMB_WORK"/config_abuild/*.rsa.pub; do cp "$k" "$DIST_DIR/keys/"; done
cp "$OUT_DIR/u-boot.img" "$DIST_DIR/"
cp "$OUT_DIR/config" "$DIST_DIR/kernel/config"
cp "$OUT_DIR/sm8150-google-flame.dtb" "$DIST_DIR/kernel/"
image=no
if [ -f "$OUT_DIR/google-flame.img" ]; then
	xz -T0 -6 -c "$OUT_DIR/google-flame.img" > "$DIST_DIR/google-flame.img.xz"
	cp "$OUT_DIR/image-manifest.txt" "$DIST_DIR/"
	image=yes
fi

# GPL: the exact sources of the shipped kernel and U-Boot, plus the patches
# and build scripts (this repository at the built commit)
cp "$PMB_WORK"/cache_distfiles/linux-*.tar.gz "$PMB_WORK"/cache_distfiles/u-boot-*.tar.gz \
	"$DIST_DIR/sources/"
commit="$(git -C "$root" rev-parse HEAD)"
git -C "$root" archive --format=tar.gz --prefix="pixel4flame_linux-${commit%"${commit#????????????}"}/" \
	-o "$DIST_DIR/sources/pixel4flame_linux-${commit%"${commit#????????????}"}.tar.gz" HEAD

pin() { sed -n "s/^$1=//p" "$root/pmaports-overlay/pmaports.pin"; }
{
	echo "# Sources of this build"
	echo
	echo "- This repository: commit \`$commit\` (\`sources/pixel4flame_linux-*.tar.gz\`)."
	echo "- pmaports: branch \`$(pin branch)\`, commit \`$(pin commit)\`, with \`pmaports-overlay/\` on top."
	echo "- Kernel: \`$(sed -n 's/^url=//p' "$root/pmaports-overlay/device/testing/linux-postmarketos-qcom-sm8150/APKBUILD" | tr -d '"')\`, tarball in \`sources/\`, patches in \`pmaports-overlay/device/testing/linux-postmarketos-qcom-sm8150/\`."
	echo "- U-Boot: \`$(sed -n 's/^url=//p' "$root/pmaports-overlay/device/testing/u-boot-google-flame/APKBUILD" | tr -d '"')\` at \`$(sed -n 's/^_commit=//p' "$root/pmaports-overlay/device/testing/u-boot-google-flame/APKBUILD" | tr -d '"')\`, tarball in \`sources/\`, patches in \`pmaports-overlay/device/testing/u-boot-google-flame/\`."
	if [ "$image" = yes ]; then
		echo "- Image: the packages above plus postmarketOS \`$channel\` and Alpine binary packages, listed with their versions in \`image-manifest.txt\`; their sources are in pmaports (https://gitlab.postmarketos.org/postmarketOS/pmaports) and aports (https://gitlab.alpinelinux.org/alpine/aports) at the branch of that channel."
	fi
	echo "- Build time (SOURCE_DATE_EPOCH): $(git -C "$root" log -1 --format=%ct)."
} > "$DIST_DIR/SOURCES.md"

(cd "$DIST_DIR" && find . -type f ! -name SHA256SUMS | sed 's|^\./||' | sort | xargs sha256sum > SHA256SUMS)
echo "release files in $DIST_DIR:"
(cd "$DIST_DIR" && find . -type f | sort)
