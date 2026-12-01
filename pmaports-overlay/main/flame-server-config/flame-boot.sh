#!/bin/sh
# SPDX-License-Identifier: MIT
# flame-boot: known-good fallback kernel and try-once kernel updates for
# systemd-boot running on U-Boot's EFI (google-flame).
#
# The main entry (pmos.conf) is written by boot-deploy on every kernel or
# initramfs change. flame-boot keeps a copy of a known-good kernel as
# pmos-fallback.conf and can boot a new kernel exactly once:
#   loader.conf default = fallback, EFI LoaderEntryOneShot = new entry.
# systemd-boot consumes the one-shot variable, so if the new kernel panics,
# hangs (watchdog / power cycle) or is unhealthy, the next boot lands on the
# fallback. After a healthy trial boot "bless" makes the new kernel default.
# U-Boot keeps EFI variables volatile at runtime; they are persisted by
# writing VarToFile to the ESP file named by RTStorageVolatile.
#
# A trial boots through a copy of the entry (flame-trial.conf) that logs the
# kernel to the screen from the first moment (earlycon on the EFI
# framebuffer, which lies in reserved memory). If a trial hangs, the screen
# shows where. On 2026-11-20 two of four quiet trial boots of pmos.conf hung
# right after U-Boot, while no verbose trial boot did.
#
# Usage: flame-boot status | snapshot | trial [entry] | bless [timeout]
#        flame-boot kernel-upgrade <apk file or package> | test-panic
#        flame-boot test-watchdog  (prove the U-Boot watchdog: no qcom_wdt)
#        flame-boot uboot-fastboot (next boot stops once in U-Boot fastboot)
#        flame-boot running-main   (exit 0 when the main kernel is running)
set -eu
FLAME_TAG=flame-boot
. /usr/lib/flame/common.sh

ESP=/boot
ENTRIES=$ESP/loader/entries
MAIN=pmos.conf
FALLBACK=pmos-fallback.conf
TRIAL=flame-trial.conf
TRIAL_OPTS="earlycon=efifb keep_bootcon loglevel=7 console=tty0"
FBDIR=$ESP/fallback
LOADER_CONF=$ESP/loader/loader.conf
STATE=/var/lib/flame-boot
EFIVARS=/sys/firmware/efi/efivars
LOADER_GUID=4a67b082-0a4c-41cf-b6c7-440b29bb8c4f
UBOOT_GUID=b2ac5fc9-92b7-4acd-aeac-11e818c3130c

die() {
	flame_log err "$1"
	exit 1
}

# Read an EFI variable holding a string (UTF-16 or ASCII) as ASCII
efivar_get() {
	local f="$EFIVARS/$1-$2"
	[ -e "$f" ] || return 0
	tail -c +5 "$f" | tr -d '\000'
}

# efivar_set <name> <guid> <ascii value>: NV|BS|RT, UTF-16LE + NUL, one write
efivar_set() {
	local f="$EFIVARS/$1-$2" tmp oct
	tmp=$(mktemp)
	{
		printf '\007\000\000\000'
		for oct in $(printf '%s' "$3" | od -An -to1 -v); do
			printf "\\$oct\\000"
		done
		printf '\000\000'
	} > "$tmp"
	if [ -e "$f" ]; then
		chattr -i "$f" 2>/dev/null || true
	fi
	cat "$tmp" > "$f"
	rm -f "$tmp"
}

# Persist U-Boot's runtime variable store to the ESP
efivars_persist() {
	local name
	name=$(efivar_get RTStorageVolatile "$UBOOT_GUID")
	[ -n "$name" ] || die "U-Boot RTStorageVolatile not exported, cannot persist EFI variables"
	tail -c +5 "$EFIVARS/VarToFile-$UBOOT_GUID" > "$ESP/$name.new"
	mv -f "$ESP/$name.new" "$ESP/$name"
	sync
}

loader_default() {
	{
		echo "# managed by flame-boot"
		echo "default $1"
		echo "timeout 0"
		echo "editor no"
	} > "$LOADER_CONF.new"
	mv -f "$LOADER_CONF.new" "$LOADER_CONF"
	sync
}

entry_field() {
	sed -n "s/^$2[[:space:]]\{1,\}//p" "$ENTRIES/$1" | head -n 1
}

kbuild() {
	uname -v | cut -d' ' -f1
}

cmd_status() {
	echo "running:   $(uname -r) $(kbuild)"
	echo "selected:  $(efivar_get LoaderEntrySelected "$LOADER_GUID")"
	echo "default:   $(sed -n 's/^default //p' "$LOADER_CONF" 2>/dev/null)"
	echo "oneshot:   $(efivar_get LoaderEntryOneShot "$LOADER_GUID")"
	if [ -f "$ENTRIES/$FALLBACK" ]; then
		echo "fallback:  $(entry_field "$FALLBACK" title)"
	else
		echo "fallback:  none"
	fi
	echo "trial:     $(cat "$STATE/trial" 2>/dev/null || echo none)"
}

# The main kernel runs: booted from pmos.conf, or from the blessed trial copy
# of it (same kernel, initramfs and DTB) until the next reboot
running_main() {
	local sel
	sel=$(efivar_get LoaderEntrySelected "$LOADER_GUID")
	[ "$sel" = "$MAIN" ] && return 0
	[ "$sel" = "$TRIAL" ] && [ ! -e "$STATE/trial" ] &&
		[ "$(cat "$STATE/trial-source" 2>/dev/null)" = "$MAIN" ]
}

cmd_snapshot() {
	local sel linux initrd dtb opts rel
	sel=$(efivar_get LoaderEntrySelected "$LOADER_GUID")
	running_main || die "running entry is '$sel'; only the running $MAIN kernel can become the fallback"
	[ ! -e "$STATE/trial" ] || die "a trial is pending; reboot or clear $STATE/trial first"
	linux=$(entry_field "$MAIN" linux)
	initrd=$(entry_field "$MAIN" initrd)
	dtb=$(entry_field "$MAIN" devicetree)
	opts=$(entry_field "$MAIN" options)
	rel=$(uname -r)
	mkdir -p "$FBDIR" "$STATE"
	cp "$ESP/${linux#/}" "$FBDIR/linux.efi"
	cp "$ESP/${initrd#/}" "$FBDIR/initramfs"
	[ -z "$dtb" ] || cp "$ESP/${dtb#/}" "$FBDIR/$(basename "$dtb")"
	{
		echo "title postmarketOS fallback ($rel $(kbuild))"
		echo "sort-key postmarketOS-fallback"
		echo "linux /fallback/linux.efi"
		echo "initrd /fallback/initramfs"
		echo "options $opts"
		[ -z "$dtb" ] || echo "devicetree /fallback/$(basename "$dtb")"
	} > "$ENTRIES/$FALLBACK"
	# Keep the fallback kernel's modules: an upgrade may remove this directory
	tar -C /lib/modules -czf "$STATE/modules.tar.gz.new" "$rel"
	mv -f "$STATE/modules.tar.gz.new" "$STATE/modules.tar.gz"
	echo "$rel" > "$STATE/fallback-release"
	# Module trees restored for older fallback kernels belong to no package;
	# drop them once they are neither running nor the fallback any more
	local d
	for d in /lib/modules/*; do
		[ -d "$d" ] || continue
		[ "${d##*/}" != "$rel" ] || continue
		apk info -W "$d" >/dev/null 2>&1 && continue
		rm -rf "$d"
		flame_log info "removed the modules of an old fallback kernel: ${d##*/}"
	done
	loader_default "$MAIN"
	sync
	flame_log info "snapshot: fallback kernel is now $rel $(kbuild)"
}

cmd_trial() {
	local entry="${1:-$MAIN}" rel
	[ -f "$ENTRIES/$FALLBACK" ] || die "no fallback entry; run 'flame-boot snapshot' first"
	[ -f "$ENTRIES/$entry" ] || die "no entry $entry"
	rel=$(cat "$STATE/fallback-release")
	if [ ! -d "/lib/modules/$rel" ]; then
		tar -C /lib/modules -xzf "$STATE/modules.tar.gz"
		flame_log info "restored modules of the fallback kernel $rel"
	fi
	# The verbose copy that the trial boots (see the header)
	sed -e "s/^title .*/title flame-boot trial of $entry (verbose)/" \
		-e 's/^sort-key .*/sort-key zz-flame-trial/' \
		-e 's/^options quiet /options /' -e '/^options /s/ quiet / /' \
		-e '/^options /s/ quiet$//' \
		-e "s|^options \(.*\)|options \1 $TRIAL_OPTS|" \
		"$ENTRIES/$entry" > "$ENTRIES/$TRIAL"
	loader_default "$FALLBACK"
	efivar_set LoaderEntryOneShot "$LOADER_GUID" "$TRIAL"
	efivars_persist
	echo "$entry" > "$STATE/trial-source"
	echo "$entry $TRIAL $(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$STATE/trial"
	sync
	flame_log info "trial armed: next boot tries $entry once (as $TRIAL), then falls back to $FALLBACK"
}

healthy() {
	rc-service sshd status >/dev/null 2>&1 || return 1
	ip -4 addr show wlan0 2>/dev/null | grep -q "inet " || return 1
	return 0
}

cmd_bless() {
	local timeout="${1:-300}" sel entry boot waited=0
	[ -f "$STATE/trial" ] || return 0
	if grep -qw "flame.test=watchdog" /proc/cmdline; then
		flame_log notice "watchdog test boot: not blessing; the hardware watchdog must reset the board"
		return 0
	fi
	entry=$(cut -d' ' -f1 "$STATE/trial")
	boot=$(cut -d' ' -f2 "$STATE/trial")
	# Trials armed before the verbose copy existed: "<entry> <date>"
	case "$boot" in *.conf) ;; *) boot=$entry ;; esac
	sel=$(efivar_get LoaderEntrySelected "$LOADER_GUID")
	if [ "$sel" = "$FALLBACK" ]; then
		rm -f "$STATE/trial" "$ENTRIES/$TRIAL"
		flame_alert crit "trial boot of $entry FAILED; running the fallback kernel $(uname -r) $(kbuild)"
		return 0
	fi
	if [ "$sel" != "$boot" ]; then
		flame_log warning "booted '$sel' while the trial boots '$boot'; leaving the trial state alone"
		return 0
	fi
	while ! healthy; do
		if [ "$waited" -ge "$timeout" ]; then
			rm -f "$STATE/trial"
			sync
			flame_alert crit "trial kernel $(uname -r) $(kbuild) unhealthy after ${timeout}s (sshd/wlan0); rebooting into the fallback"
			sleep 5
			reboot
			return 0
		fi
		sleep 10
		waited=$((waited + 10))
	done
	# This boot keeps running from the copy; the next one uses the entry
	rm -f "$STATE/trial" "$ENTRIES/$TRIAL"
	if [ "$entry" = "$MAIN" ]; then
		loader_default "$MAIN"
		flame_alert info "trial kernel $(uname -r) $(kbuild) healthy after ${waited}s; it is the default now"
	else
		sync
		flame_alert info "trial entry $entry ($(uname -r) $(kbuild)) healthy after ${waited}s; default unchanged"
	fi
}

cmd_kernel_upgrade() {
	[ $# -ge 1 ] || die "usage: flame-boot kernel-upgrade <apk file or package>"
	cmd_snapshot
	apk add "$@"
	cmd_trial "$MAIN"
	echo "New kernel installed and armed for one trial boot. Reboot to try it."
}

cmd_test_panic() {
	# A trial entry that panics deterministically right after the kernel
	# starts (rdinit exits: "Attempted to kill init"), to prove the rollback.
	sed -e 's/^title .*/title flame-boot rollback test (panics)/' \
		-e 's/^sort-key .*/sort-key zz-flame-test/' \
		-e 's|^options \(.*\)|options \1 rdinit=/bin/false panic=5|' \
		"$ENTRIES/$MAIN" > "$ENTRIES/flame-test-panic.conf"
	cmd_trial flame-test-panic.conf
	echo "Armed. Reboot now: expect a panic, an automatic reboot and the fallback kernel."
}

cmd_test_watchdog() {
	# A trial entry without the Linux watchdog driver: nothing services the
	# watchdog that U-Boot started, as in a hang between U-Boot and the
	# userspace daemon. The board must reset about 30 s after U-Boot hands
	# over, and the next boot lands on the fallback.
	sed -e 's/^title .*/title flame-boot watchdog test (no qcom_wdt)/' \
		-e 's/^sort-key .*/sort-key zz-flame-test/' \
		-e 's|^options \(.*\)|options \1 initcall_blacklist=qcom_watchdog_driver_init flame.test=watchdog|' \
		"$ENTRIES/$MAIN" > "$ENTRIES/flame-test-watchdog.conf"
	cmd_trial flame-test-watchdog.conf
	echo "Armed. Reboot now: expect a reset about 30 s after U-Boot, then the fallback kernel."
}

[ "$(id -u)" = 0 ] || die "run as root"
case "${1:-status}" in
status) cmd_status ;;
snapshot) cmd_snapshot ;;
trial) shift; cmd_trial "$@" ;;
bless) shift; cmd_bless "$@" ;;
kernel-upgrade) shift; cmd_kernel_upgrade "$@" ;;
test-panic) cmd_test_panic ;;
test-watchdog) cmd_test_watchdog ;;
uboot-fastboot)
	# u-boot-google-flame r4+: U-Boot removes the flag and enters its own
	# fastboot (Google USB IDs) once; "fastboot continue" boots on
	: > "$ESP/flame-fastboot"
	sync
	flame_log notice "U-Boot fastboot requested for the next boot"
	echo "Requested. Reboot now: U-Boot enters fastboot once; 'fastboot continue' boots on."
	;;
running-main) running_main ;;
*) die "unknown command '$1'" ;;
esac
