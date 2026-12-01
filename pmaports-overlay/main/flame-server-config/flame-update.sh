#!/bin/sh
# SPDX-License-Identifier: MIT
# flame-update: package updates through the kernel rollback (policy: an
# alert when updates appear, a human runs the update).
#
#   flame-update --check   apk update; alert once per new set of updates
#                          (crond, /etc/periodic/daily)
#   flame-update [-y] [--no-hooks]
#       1. pre-update hooks: every executable in /etc/flame/pre-update.d,
#          in name order (a backup, for example); one that fails stops
#          the update
#       2. flame-boot snapshot: the running kernel becomes the fallback
#       3. apk upgrade (pinned packages stay: our kernel by checksum,
#          systemd-boot by version)
#       4. if /boot changed (initramfs, kernel, DTB, systemd-boot), arm a
#          trial boot of the main entry; otherwise nothing to test
#   Reboot afterwards to load updated libraries and services.
#
# systemd-boot is held at its installed version (world: systemd-boot=<ver>):
# a broken bootloader is the one failure the fallback kernel cannot catch.
# Upgrade it on purpose, with the phone at hand: apk add systemd-boot=<new>.
set -u
FLAME_TAG=flame-update
. /usr/lib/flame/common.sh
STATE=/var/lib/flame/updates-available
BOOT_FILES="/boot/linux.efi /boot/initramfs /boot/sm8150-google-flame.dtb /boot/EFI/BOOT/BOOTAA64.EFI"

die() {
	flame_log err "$1"
	exit 1
}

upgradable() {
	apk version -l '<' 2>/dev/null | tail -n +2 | awk '{print $1 " -> " $3}'
}

hold_bootloader() {
	local v
	grep -q '^systemd-boot=' /etc/apk/world && return 0
	v=$(apk info -e -v systemd-boot 2>/dev/null) || return 0
	v=${v#systemd-boot-}
	apk add -q "systemd-boot=$v" && flame_log info "holding systemd-boot at $v"
}

boot_sums() {
	sha256sum $BOOT_FILES 2>/dev/null
}

cmd_check() {
	local list n
	apk update -q >/dev/null 2>&1 || {
		flame_log warning "apk update failed; update check skipped"
		return 0
	}
	list=$(upgradable)
	if [ -z "$list" ]; then
		rm -f "$STATE"
		return 0
	fi
	[ "$list" = "$(cat "$STATE" 2>/dev/null)" ] && return 0
	mkdir -p "${STATE%/*}"
	echo "$list" > "$STATE"
	n=$(echo "$list" | wc -l)
	flame_alert info "$n package update(s) available, run flame-update: $(echo "$list" | cut -d' ' -f1 | head -n 8 | tr '\n' ' ')"
}

cmd_update() {
	local yes=0 hooks=1 list before after sel hook
	for a in "$@"; do
		case "$a" in
		-y) yes=1 ;;
		--no-hooks) hooks=0 ;;
		*) die "unknown option $a" ;;
		esac
	done
	[ ! -e /var/lib/flame-boot/trial ] || die "a kernel trial is pending; reboot (and let it bless) first"
	if ! flame-boot running-main; then
		sel=$(flame-boot status | sed -n 's/^selected: *//p')
		die "running '$sel', not the main kernel; finish the rollback (or reboot) first"
	fi

	apk update -q || die "apk update failed"
	hold_bootloader
	list=$(upgradable)
	if [ -z "$list" ]; then
		echo "No updates."
		rm -f "$STATE"
		return 0
	fi
	echo "Updates:"
	echo "$list" | sed 's/^/  /'
	if [ "$yes" = 0 ]; then
		printf 'Proceed (pre-update hooks, snapshot, apk upgrade)? [y/N] '
		read -r a
		[ "$a" = y ] || [ "$a" = Y ] || exit 0
	fi

	if [ "$hooks" = 1 ]; then
		for hook in "${FLAME_PRE_UPDATE_DIR:-/etc/flame/pre-update.d}"/*; do
			[ -f "$hook" ] && [ -x "$hook" ] || continue
			echo "Pre-update hook ${hook##*/}..."
			"$hook" || die "pre-update hook ${hook##*/} failed; update stopped (--no-hooks skips the hooks)"
		done
	fi
	flame-boot snapshot || die "flame-boot snapshot failed"
	before=$(boot_sums)
	apk upgrade || die "apk upgrade failed; the system may be half updated (apk fix)"
	after=$(boot_sums)
	rm -f "$STATE"

	if [ "$before" != "$after" ]; then
		flame-boot trial pmos.conf || die "flame-boot trial failed"
		if [ "$(echo "$before" | grep BOOTAA64)" != "$(echo "$after" | grep BOOTAA64)" ]; then
			echo "WARNING: systemd-boot changed on the ESP; the fallback cannot cover a broken bootloader."
		fi
		flame_alert info "updates installed; boot files changed, a trial boot is armed: reboot to test"
		echo "Boot files changed: a trial boot is armed. Reboot now to test it."
	else
		flame_alert info "updates installed; reboot to load them"
		echo "Done. Reboot to load updated libraries and services."
	fi
}

[ "$(id -u)" = 0 ] || die "run as root"
case "${1:-}" in
--check) cmd_check ;;
*) cmd_update "$@" ;;
esac
