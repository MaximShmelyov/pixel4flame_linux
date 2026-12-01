#!/bin/sh
# SPDX-License-Identifier: MIT
# flame-kmsg: keep the kernel log of every boot on disk, fsync'ed, so a boot
# that ends in a hang or a hardware reset can be read afterwards. (logbookd
# keeps the log in RAM until shutdown, and ramoops is empty after a reboot.)
#
# One file per boot, boot-NNNNN.log: a header, the /dev/kmsg records as they
# come, and a heartbeat line every HEARTBEAT seconds. The last heartbeat shows
# how long userspace ran and whether the watchdog petters were still alive.
# A file without a "clean stop" line belongs to a boot that did not get through
# an orderly shutdown (the line is written when this service stops; records of
# the rest of the shutdown follow it). Records from a kernel that stops all I/O are lost.

[ ! -r /etc/conf.d/flame-kmsg ] || . /etc/conf.d/flame-kmsg

LOGDIR="${LOGDIR:-/var/log/flame-kmsg}"
KMSG="${KMSG:-/dev/kmsg}"
KEEP="${KEEP:-20}"
MAX_KB="${MAX_KB:-8192}"
HEARTBEAT="${HEARTBEAT:-10}"
PETTERS="${PETTERS:-flame-watchdog flame-watchdog.pmic}"
RUNDIR="${RUNDIR:-/run}"
SYS="${SYS:-/sys}"

up() {
	local u
	read -r u _ < /proc/uptime
	echo "$u"
}

note() {
	echo "flame-kmsg [$(up)] $*" >> "$log"
}

pet_state() {
	local s pid
	for s in $PETTERS; do
		pid=$(cat "$RUNDIR/$s.pid" 2>/dev/null)
		if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
			printf ' %s=alive' "$s"
		else
			printf ' %s=dead' "$s"
		fi
	done
}

usb_state() {
	local d
	for d in "$SYS"/bus/usb/devices/[0-9]*-[1-9]*; do
		case "$d" in *:*) continue ;; esac
		[ -r "$d/speed" ] || continue
		printf ' %s@%s' "${d##*/}" "$(cat "$d/speed" 2>/dev/null)"
	done
}

heartbeat() {
	note "alive$(pet_state)"
	fsync "$log"
	# sysfs last and in the background: a read may block on a stuck driver
	( echo "flame-kmsg [$(up)] wlan0=$(cat "$SYS/class/net/wlan0/operstate" 2>/dev/null) role=$(cat "$SYS/class/typec/port0/data_role" 2>/dev/null) usb:$(usb_state)" >> "$log" ) &
}

# The kernel log from the start of the buffer. cat ends when the reader was
# overrun (EPIPE); start over then, the records repeat.
follow() {
	trap - TERM INT
	while :; do
		cat "$KMSG" >> "$log" 2>/dev/null
		note "log reader restarted, records repeat from here"
		sleep 5
	done
}

# The subshell first, or it would restart cat
stop_reader() {
	local c
	[ -n "$reader" ] || return 0
	c=$(pgrep -P "$reader")
	kill -KILL "$reader" $c 2>/dev/null
	reader=
}

finish() {
	trap - TERM INT
	stop_reader
	note "clean stop"
	fsync "$log"
	exit 0
}

mkdir -p "$LOGDIR" && chmod 700 "$LOGDIR" || exit 1
umask 077
prev=$(ls "$LOGDIR" | sed -n 's/^boot-\([0-9]\{5\}\)\.log$/\1/p' | sort | tail -n 1)
n=$(echo "${prev:-0}" | sed 's/^0*//')
log=$(printf '%s/boot-%05d.log' "$LOGDIR" $((${n:-0} + 1)))
reader=

# The init script writes the shutdown mark there
echo "$log" > "$RUNDIR/flame-kmsg.path"

note "started $(date -u +%Y-%m-%dT%H:%M:%SZ) (clock may be wrong this early) kernel $(uname -r) $(uname -v)"
note "boot_id $(cat /proc/sys/kernel/random/boot_id 2>/dev/null)"
if [ -n "$prev" ]; then
	if grep -q '^flame-kmsg .* clean stop$' "$LOGDIR/boot-$prev.log"; then
		note "previous boot-$prev.log: stopped cleanly"
	else
		note "previous boot-$prev.log: NO clean stop (hang, reset or power loss)"
	fi
fi
fsync "$log" "$LOGDIR"

ls "$LOGDIR" | grep '^boot-[0-9]\{5\}\.log$' | sort -r | tail -n +$((KEEP + 1)) |
	while read -r f; do rm -f "$LOGDIR/$f"; done

trap finish TERM INT
follow &
reader=$!
last=0 t=0 full=0
while :; do
	[ $((t % HEARTBEAT)) -ne 0 ] || heartbeat
	size=$(stat -c %s "$log" 2>/dev/null || echo 0)
	if [ "$size" != "$last" ]; then
		fsync "$log"
		last=$size
	fi
	if [ "$full" -eq 0 ] && [ "$size" -gt $((MAX_KB * 1024)) ]; then
		full=1
		stop_reader
		note "size limit ${MAX_KB} kB reached, kernel records stop here"
		HEARTBEAT=60
	fi
	sleep 1
	t=$((t + 1))
done
