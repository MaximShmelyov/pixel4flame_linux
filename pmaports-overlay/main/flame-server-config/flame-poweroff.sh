#!/bin/sh
# SPDX-License-Identifier: MIT
# flame-poweroff: switch the phone off so that it stays off.
#
#   flame-poweroff [-w SECONDS]   wait for the USB cable to be unplugged
#                                 (default 300 s), then power off
#   flame-poweroff -n             only report what would happen
#   flame-poweroff -f             ignore a busy job or apk and an
#                                 unreadable PMIC watchdog register
#   flame-poweroff -c             cancel while it waits for the cable
#
# Plain "poweroff" is not enough (docs/usage.md, "Power off"):
#   - with USB power the PMIC turns the phone on again, and U-Boot boots Linux
#   - on shutdown the flame-watchdog services leave the watchdogs armed on
#     purpose; here they are disarmed and the PMIC one is read back
# With the watchdogs disarmed nothing resets a shutdown that hangs: if the
# phone still answers after a minute or two, hold the power button.
#
# The work runs in its own session, so losing the SSH connection (USB network
# goes away with the cable) does not stop it. Ctrl-C cancels the wait.
set -u
FLAME_TAG=flame-poweroff
. "${FLAME_LIB:-/usr/lib/flame/common.sh}"

RUN="${RUN:-/run}"
PIDFILE="$RUN/flame-poweroff.pid"
PHASE="$RUN/flame-poweroff.phase"
LOG="$RUN/flame-poweroff.log"
# A job that must not be cut off (a backup, say) holds a flock on a file
# here while it runs
BUSY_DIR="${BUSY_DIR:-/run/flame/busy}"
USB_ONLINE="${USB_ONLINE:-/sys/class/power_supply/pm8150b-charger/online}"
PMIC_REGS="${PMIC_REGS:-/sys/kernel/debug/regmap/0-00/registers}"
# PM8150 PON watchdog S2_CTL2; bit 7 = enabled
WDT_REG=0x857
POWEROFF="${POWEROFF:-poweroff}"
# The cable must stay out this long before the shutdown starts
UNPLUG_SETTLE="${UNPLUG_SETTLE:-5}"
# In stop order; started again in reverse if the shutdown is called off
WATCH_SERVICES="flame-health flame-watchdog.pmic flame-watchdog"

wait_s=300 force=0 mode=run

usage() {
	cat <<-EOT
	flame-poweroff [-w SECONDS]  wait for the USB cable to be unplugged (default
	                             300 s), then power off
	flame-poweroff -n            only report what would happen
	flame-poweroff -f            ignore a busy job or apk and an unreadable
	                             PMIC watchdog register
	flame-poweroff -c            cancel while it waits for the cable
	EOT
	exit "${1:-0}"
}

say() {
	echo "$1"
	logger -t "$FLAME_TAG" -p daemon.notice -- "$1" 2>/dev/null
	return 0
}

usb_power() {
	[ "$(cat "$USB_ONLINE" 2>/dev/null)" = 1 ]
}

# PMIC watchdog state: armed, off or unknown
pmic_wdt() {
	local v
	v=$(dd if="$PMIC_REGS" bs=9 skip=$((WDT_REG)) count=1 2>/dev/null | awk '{print $2}')
	case "$v" in
	[0-7][0-9a-f]) echo off ;;
	[89a-f][0-9a-f]) echo armed ;;
	*) echo unknown ;;
	esac
}

# What must not be interrupted, or nothing
busy() {
	local f
	for f in "$BUSY_DIR"/*.lock; do
		[ -e "$f" ] || continue
		if ! flock -n "$f" true 2>/dev/null; then
			f=${f##*/}
			echo "${f%.lock} is running"
			return 0
		fi
	done
	if pgrep -x apk >/dev/null || pgrep -x mkinitfs >/dev/null; then
		echo "apk or mkinitfs is running"
	fi
}

started() {
	rc-service -q "$1" status >/dev/null 2>&1
}

pending() {
	local pid
	pid=$(cat "$PIDFILE" 2>/dev/null) || return 1
	[ -n "$pid" ] && kill -0 "$pid" 2>/dev/null
}

# Wait until the cable has been out for UNPLUG_SETTLE seconds
wait_unplugged() {
	local left="$wait_s" out=0
	! usb_power || say "Unplug the USB cable now (waiting up to $wait_s s; Ctrl-C or flame-poweroff -c cancels)."
	while [ "$out" -lt "$UNPLUG_SETTLE" ]; do
		if usb_power; then
			out=0
			[ "$left" -gt 0 ] || return 1
			[ $((left % 60)) -ne 0 ] || [ "$left" -eq "$wait_s" ] || say "still on USB power, $left s left"
		else
			out=$((out + 1))
		fi
		left=$((left - 1))
		sleep 1
	done
}

# Undo the stops and leave the phone running
call_off() {
	local s order=""
	say "NOT powering off: $1"
	for s in $WATCH_SERVICES; do order="$s $order"; done
	for s in $order; do
		case " $stopped " in *" $s "*) rc-service "$s" start ;; esac
	done
	case " $stopped " in *" docker "*) rc-service docker start ;; esac
	flame_alert warning "poweroff called off: $1"
	finish 1
}

finish() {
	rm -f "$PIDFILE" "$PHASE"
	exit "$1"
}

worker() {
	local s w b
	stopped=""
	echo $$ > "$PIDFILE"
	echo wait > "$PHASE"
	trap 'say "cancelled; the phone stays on"; finish 130' TERM
	if ! wait_unplugged; then
		say "USB power still connected after $wait_s s; the phone stays on"
		finish 1
	fi
	echo commit > "$PHASE"
	# Not trap '': an ignored signal would be inherited by restarted services
	trap : TERM

	b=$(busy)
	if [ -n "$b" ] && [ "$force" -eq 0 ]; then
		say "$b; try again later or use -f. The phone stays on"
		finish 1
	fi
	flame_alert info "powering off on request" 2>/dev/null
	# Containers get their time to stop while the watchdogs are still petted
	if started docker; then
		say "stopping docker"
		timeout 120 rc-service docker stop
		stopped=docker
	fi
	for s in $WATCH_SERVICES; do
		started "$s" || continue
		say "stopping $s"
		timeout 30 rc-service "$s" stop
		# Also stops what needs it, so it is remembered even on failure
		stopped="$stopped $s"
	done
	w=$(pmic_wdt)
	say "PMIC watchdog: $w"
	case "$w" in
	armed) call_off "the PMIC watchdog is still armed" ;;
	unknown) [ "$force" -eq 1 ] || call_off "cannot read the PMIC watchdog register" ;;
	esac
	! usb_power || call_off "USB power is connected again"
	sync
	say "powering off"
	rm -f "$PIDFILE" "$PHASE"
	"$POWEROFF" || call_off "the poweroff command failed"
}

report() {
	local b s
	if usb_power; then
		echo "USB power:     connected (unplug it first, the PMIC would turn the phone on again)"
	else
		echo "USB power:     not connected"
	fi
	echo "PMIC watchdog: $(pmic_wdt)"
	for s in docker $WATCH_SERVICES; do
		if started "$s"; then echo "to stop:       $s"; else echo "not running:   $s"; fi
	done
	b=$(busy)
	echo "busy:          ${b:-no}"
	if pending; then echo "pending:       yes ($(cat "$PHASE" 2>/dev/null))"; else echo "pending:       no"; fi
	echo "Nothing was changed."
}

cancel() {
	if ! pending; then
		echo "no poweroff is pending"
		return 1
	fi
	if [ "$(cat "$PHASE" 2>/dev/null)" != wait ]; then
		echo "too late: the shutdown has started"
		return 1
	fi
	kill -TERM "$(cat "$PIDFILE")" && echo "cancelled; the phone stays on"
}

front() {
	local pid tailpid rc int=0 args="-w $wait_s"
	if pending; then
		echo "a poweroff is already pending (flame-poweroff -c cancels it)"
		exit 1
	fi
	[ "$force" -eq 0 ] || args="$args -f"
	echo "Planned downtime: pause any monitor that watches this phone, or it will raise an alert."
	echo "To turn the phone on: plug the cable in (it usually starts by itself) or press power briefly."
	: > "$LOG"
	# shellcheck disable=SC2086
	setsid "$0" $args --worker >> "$LOG" 2>&1 < /dev/null &
	pid=$!
	tail -n +1 -f "$LOG" &
	tailpid=$!
	# Only INT: a lost SSH session (HUP, or TERM from sudo) must not cancel
	trap 'int=1; kill -TERM "$pid" 2>/dev/null' INT
	wait "$pid"; rc=$?
	# wait returns early when a signal is handled
	while kill -0 "$pid" 2>/dev/null; do wait "$pid"; rc=$?; done
	sleep 1
	kill "$tailpid" 2>/dev/null
	# Ctrl-C took the tail with it
	[ "$int" -eq 0 ] || tail -n 1 "$LOG"
	exit "$rc"
}

[ -z "${FLAME_SOURCE_ONLY:-}" ] || return 0

while [ $# -gt 0 ]; do
	case "$1" in
	-w) wait_s="${2:-}"; shift
		case "$wait_s" in ''|*[!0-9]*) echo "-w needs a number of seconds" >&2; exit 2 ;; esac ;;
	-f|--force) force=1 ;;
	-n|--dry-run) mode=report ;;
	-c|--cancel) mode=cancel ;;
	--worker) mode=worker ;;
	-h|--help) usage ;;
	*) usage 2 >&2 ;;
	esac
	shift
done
if [ "$(id -u)" -ne 0 ]; then
	set -- -w "$wait_s"
	[ "$force" -eq 0 ] || set -- "$@" -f
	case "$mode" in report) set -- "$@" -n ;; cancel) set -- "$@" -c ;; esac
	exec sudo "$0" "$@"
fi
case "$mode" in
run) front ;;
*) "$mode" ;;
esac
