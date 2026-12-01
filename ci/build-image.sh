#!/bin/sh
# SPDX-License-Identifier: MIT
# Build the google-flame rootfs image: forked kernel and U-Boot, the flame-*
# server packages, OpenRC.
#
# Two kinds of image:
# - generic (default; CI and releases): no personal data. Login "user" with
#   the initial password "flame", which must be changed at the first login;
#   password login only over the USB cable (172.16.42.1); no SSH key, no
#   machine-id, no SSH host keys (each device makes its own on first boot).
#   Then "sudo flame-setup".
# - personal: PMB_SSH_KEY_GLOB names public key(s) to authorize; no password
#   login at all. pmbootstrap asks for the password unless PMB_PASSWORD is
#   set, so run it in a terminal, e.g. from PowerShell:
#     wsl -- env PMB_SSH_KEY_GLOB='<path to your public key>' \
#       PMB_TIMEZONE=Europe/Berlin sh <repo>/ci/build-image.sh
#
# Env: as ci/build-kernel.sh, plus
#   PMB_SSH_KEY_GLOB  public key(s) for SSH login     (unset: generic image)
#   PMB_PASSWORD      the user's password             (generic: flame)
#   PMB_HOSTNAME      device hostname                 (flame)
#   PMB_USER          login user                      (user)
#   PMB_TIMEZONE      tz database name                (UTC)
#   FLAME_APK_REPO    the project's apk repository, without the channel
#                     (the GitHub Pages site; empty: none)
# Results in $OUT_DIR: google-flame.img (flash to userdata), u-boot.img
# (flash to boot) and image-manifest.txt. Needs sudo (loop mount).
set -e  # also when invoked as 'sh script', where the shebang flag is ignored

root="$(cd "$(dirname "$0")/.." && pwd)"
: "${PMBOOTSTRAP_REF:=3.12.1}"
: "${PMB_DIR:=$HOME/pmbootstrap}"
: "${PMAPORTS_DIR:=$HOME/pmaports-flame}"
: "${PMB_WORK:=$HOME/.local/var/pmbootstrap}"
: "${OUT_DIR:=$root/out}"
: "${PMB_HOSTNAME:=flame}"
: "${PMB_USER:=user}"
: "${PMB_TIMEZONE:=UTC}"
: "${PMB_SSH_KEY_GLOB:=}"
: "${FLAME_APK_REPO=https://maximshmelyov.github.io/pixel4flame_linux}"
export PMB_DIR PMAPORTS_DIR PMB_WORK PMB_HOSTNAME PMB_USER PMB_TIMEZONE PMB_SSH_KEY_GLOB

if [ -n "$PMB_SSH_KEY_GLOB" ]; then
	kind=personal
	# shellcheck disable=SC2086
	ls $PMB_SSH_KEY_GLOB >/dev/null 2>&1 || { echo "error: no key matches $PMB_SSH_KEY_GLOB" >&2; exit 1; }
else
	kind=generic
	: "${PMB_PASSWORD:=flame}"
fi
echo "image: $kind"

sh "$root/ci/prepare-pmaports.sh" "$PMAPORTS_DIR"

# Our packages first, so install never falls back to the binary repo kernel
packages="flame-server-config,flame-docker"
# shellcheck disable=SC2046
sh "$root/ci/pmb.sh" build --arch aarch64 linux-postmarketos-qcom-sm8150 u-boot-google-flame \
	$(echo "$packages" | tr , ' ')

# --zap: start from clean chroots, never from a previous half-built rootfs.
# sshd and the nftables firewall stay enabled.
set -- install --zap --add "$packages"
[ -z "${PMB_PASSWORD:-}" ] || set -- "$@" --password "$PMB_PASSWORD"
sh "$root/ci/pmb.sh" "$@"

# Guards: the rootfs must be OpenRC-based and carry the forked kernel
pmbr() { sh "$root/ci/pmb.sh" -q chroot -r -- "$@"; }
if pmbr apk info -e systemd >/dev/null 2>&1; then
	echo "error: systemd ended up in the rootfs, expected OpenRC" >&2
	exit 1
fi
pmbr apk info -e openrc >/dev/null || { echo "error: openrc missing in rootfs" >&2; exit 1; }
kver="$(sed -n 's/^pkgver=//p' "$PMAPORTS_DIR/device/testing/linux-postmarketos-qcom-sm8150/APKBUILD")"
krel="$(sed -n 's/^pkgrel=//p' "$PMAPORTS_DIR/device/testing/linux-postmarketos-qcom-sm8150/APKBUILD")"
pmbr apk info -v 2>/dev/null | grep -qxF "linux-postmarketos-qcom-sm8150-$kver-r$krel" \
	|| { echo "error: rootfs lacks linux-postmarketos-qcom-sm8150-$kver-r$krel" >&2; exit 1; }

# Manifest: what actually went into the rootfs and how it boots
manifest="$OUT_DIR/image-manifest.txt"
mkdir -p "$OUT_DIR"
{
	echo "# google-flame image manifest ($kind)"
	echo "## key packages"
	pmbr apk info -v 2>/dev/null \
		| grep -E '^(linux-postmarketos-qcom-sm8150|device-google-flame|firmware-google-flame|postmarketos-base|openrc|openssh|nftables|systemd-boot|boot-deploy|flame-|docker)-' | sort
	echo "## all packages"
	pmbr apk info -v 2>/dev/null | sort
	echo "## enabled OpenRC services"
	for rl in sysinit boot default; do
		echo "$rl: $(pmbr ls "/etc/runlevels/$rl" | tr '\n' ' ')"
	done
	echo "## systemd-boot entries"
	pmbr sh -c 'for f in /boot/loader/entries/*.conf; do echo "--- $f"; cat "$f"; done'
} > "$manifest" 2>&1
sed -n '1,/^## all packages/p' "$manifest"

# Export the image pmbootstrap wrote during install and work on a copy
export_dir="$(mktemp -d)"
sh "$root/ci/pmb.sh" export "$export_dir"
work="$(mktemp -d)"
cp -L --sparse=always "$export_dir/google-flame.img" "$work/google-flame.img"
rm -rf "$export_dir"

# pmbootstrap writes the image inside "install", so the last changes go into
# the image itself: its root partition, mounted through a loop device
mnt="$work/mnt"
mkdir -p "$mnt"
loop="$(sudo losetup -f --show -P -b 4096 "$work/google-flame.img")"
release() {
	sudo umount "$mnt" 2>/dev/null || true
	sudo losetup -d "$loop" 2>/dev/null || true
}
trap release EXIT
sudo mount "${loop}p2" "$mnt"
[ -f "$mnt/etc/os-release" ] || { echo "error: ${loop}p2 is not the root file system" >&2; exit 1; }
# Per-device identity: made on the device at first boot (machine-id by its
# OpenRC service, SSH host keys by sshd). The build host's resolv.conf
# (moved aside by flame-server-config) does not belong in the image either.
sudo rm -f "$mnt/etc/machine-id" "$mnt"/etc/ssh/ssh_host_* "$mnt/etc/resolv.conf.flame-orig"
if [ "$kind" = generic ]; then
	# Password login over USB only, and the initial password must be
	# changed at the first login (shadow: last change = day 0)
	sudo install -m 644 "$mnt/usr/share/flame-server-config/sshd-usb-password.conf" \
		"$mnt/etc/ssh/sshd_config.d/90-flame-usb-password.conf"
	sudo sed -i "s/^\($PMB_USER:[^:]*:\)[0-9]*:/\10:/" "$mnt/etc/shadow"
fi
# The project's apk repository, published with each release: flame-update
# brings new flame-* packages from it. The kernel stays pinned at the
# image's version: a postmarketOS kernel with a higher version would
# replace the fork, and a new release kernel goes in on purpose with
# flame-boot kernel-upgrade (a trial boot). A tagged repository would not
# help here: apk still prefers a higher version from an untagged one.
channel="$(sed -n 's/^channel=//p' "$PMAPORTS_DIR/pmaports.cfg")"
apk_repo_line=""
if [ -n "$FLAME_APK_REPO" ]; then
	apk_repo_line="$FLAME_APK_REPO/$channel"
	{ echo "$apk_repo_line"; sudo cat "$mnt/etc/apk/repositories"; } > "$work/repositories"
	sudo install -m 644 "$work/repositories" "$mnt/etc/apk/repositories"
fi
{ sudo cat "$mnt/etc/apk/world"; echo "linux-postmarketos-qcom-sm8150=$kver-r$krel"; } \
	| grep -v '^linux-postmarketos-qcom-sm8150$' | sort -u > "$work/world"
sudo install -m 644 "$work/world" "$mnt/etc/apk/world"
sudo umount "$mnt"
sudo losetup -d "$loop"
trap - EXIT

cp --sparse=always "$work/google-flame.img" "$OUT_DIR/google-flame.img"
rm -rf "$work"
FLAME_APK_REPO_LINE="$apk_repo_line" FLAME_KERNEL_PIN="linux-postmarketos-qcom-sm8150=$kver-r$krel" \
	python3 -I "$root/ci/verify-image.py" "$OUT_DIR/google-flame.img" "$PMB_USER" "$kind"
OUT_DIR="$OUT_DIR" sh "$root/ci/extract-uboot.sh"
sha256sum "$OUT_DIR/google-flame.img" "$OUT_DIR/u-boot.img"
echo "image ready: $OUT_DIR/google-flame.img (userdata), $OUT_DIR/u-boot.img (boot)"
