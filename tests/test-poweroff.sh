#!/bin/sh
# SPDX-License-Identifier: MIT
# Test of flame-poweroff with fake services, sysfs and poweroff command.
# Nothing is stopped or powered off. Needs root only to skip the sudo step.
# Usage: sh tests/test-poweroff.sh   (as root; runs in WSL or on the device)
set -u
root="$(cd "$(dirname "$0")/.." && pwd)"
pkg="${PKG:-$root/pmaports-overlay/main/flame-server-config}"
[ "$(id -u)" -eq 0 ] || { echo "run as root (the script re-executes itself with sudo otherwise)"; exit 2; }
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/run" "$tmp/svc" "$tmp/alert.d"
cp "$pkg/flame-poweroff.sh" "$tmp/bin/flame-poweroff"
chmod 755 "$tmp/bin/flame-poweroff"

# rc-service: state in files; the PMIC watchdog goes off with its service
cat > "$tmp/bin/rc-service" <<'EOT'
#!/bin/sh
[ "$1" != -q ] || shift
case "$2" in
status) [ -e "$T/svc/$1" ] ;;
stop)
	rm -f "$T/svc/$1"; echo "stop $1" >> "$T/calls"
	[ "$1" != flame-watchdog.pmic ] || [ -n "${STUCK_WDT:-}" ] || echo 00 > "$T/wdt"
	[ "$1" != flame-watchdog.pmic ] || [ -z "${REPLUG:-}" ] || echo 1 > "$T/online"
	[ "$1" != flame-watchdog.pmic ] || "$T/bin/regs" ;;
start) : > "$T/svc/$1"; echo "start $1" >> "$T/calls"
	case "$(trap)" in *TERM*) echo "TERM inherited" >> "$T/calls" ;; esac ;;
esac
EOT
# regmap dump: 9 bytes per register, only 0x857 matters
cat > "$tmp/bin/regs" <<'EOT'
#!/bin/sh
if [ -s "$T/wdt" ]; then
	awk -v v="$(cat "$T/wdt")" 'BEGIN{for(i=0;i<2200;i++) printf "%04x: %s\n", i, (i==2135 ? v : "11")}' > "$T/regs"
else
	: > "$T/regs"
fi
EOT
printf '#!/bin/sh\necho poweroff >> "$T/calls"\n' > "$tmp/bin/poweroff"
printf '#!/bin/sh\n[ -n "${APK:-}" ] && [ "$2" = apk ]\n' > "$tmp/bin/pgrep"
printf '#!/bin/sh\n:\n' > "$tmp/bin/logger"
chmod 755 "$tmp"/bin/*

export T="$tmp" PATH="$tmp/bin:$PATH" RUN="$tmp/run" BUSY_DIR="$tmp/busy"
export USB_ONLINE="$tmp/online" PMIC_REGS="$tmp/regs" UNPLUG_SETTLE=1
export FLAME_LIB="$pkg/flame-common.sh" FLAME_ALERT_DIR="$tmp/alert.d"
unset FLAME_SOURCE_ONLY
# Never reach the real commands
export POWEROFF="$tmp/bin/poweroff"
[ "$(command -v rc-service)" = "$tmp/bin/rc-service" ] || { echo "fake rc-service not first in PATH"; exit 2; }

fail=0
reset() { # <online> <wdt>
	rm -f "$T/calls" "$T/lock" "$T"/run/* "$T"/svc/*
	echo "$1" > "$T/online"; echo "$2" > "$T/wdt"; regs
	for s in docker flame-health flame-watchdog.pmic flame-watchdog; do : > "$T/svc/$s"; done
	: > "$T/calls"
}
check() { # <name> <want rc> <rc> <want calls, space separated>
	local got
	got=$(tr '\n' ';' < "$T/calls")
	if [ "$2" = "$3" ] && [ "$4" = "$got" ]; then
		echo "ok   $1"
	else
		echo "FAIL $1: rc $3 want $2"; echo "     calls '$got'"; echo "     want  '$4'"; fail=1
		sed 's/^/     log: /' "$T/run/flame-poweroff.log" 2>/dev/null
	fi
}
stops="stop docker;stop flame-health;stop flame-watchdog.pmic;stop flame-watchdog;"
starts="start flame-watchdog;start flame-watchdog.pmic;start flame-health;start docker;"

reset 0 80; flame-poweroff >/dev/null 2>&1; check "unplugged: stops, then poweroff" 0 $? "${stops}poweroff;"
reset 1 80; flame-poweroff -w 2 >/dev/null 2>&1; check "cable stays: nothing happens" 1 $? ""
reset 1 80; (sleep 2; echo 0 > "$T/online") & flame-poweroff -w 20 >/dev/null 2>&1
check "cable pulled while waiting" 0 $? "${stops}poweroff;"
reset 0 80; STUCK_WDT=1 flame-poweroff >/dev/null 2>&1; check "PMIC watchdog stays armed: undone" 1 $? "${stops}${starts}"
reset 0 80; REPLUG=1 flame-poweroff >/dev/null 2>&1; check "cable back during the stops: undone" 1 $? "${stops}${starts}"
reset 0 ""; STUCK_WDT=1 flame-poweroff >/dev/null 2>&1; check "register unreadable: undone" 1 $? "${stops}${starts}"
reset 0 ""; STUCK_WDT=1 flame-poweroff -f >/dev/null 2>&1; check "register unreadable, -f" 0 $? "${stops}poweroff;"
reset 0 80; APK=1 flame-poweroff >/dev/null 2>&1; check "apk running: refused" 1 $? ""
reset 0 80; mkdir -p "$T/busy"; flock "$T/busy/job.lock" sleep 6 & sleep 0.5; flame-poweroff >/dev/null 2>&1; check "busy job: refused" 1 $? ""
flame-poweroff -f >/dev/null 2>&1; check "busy job, -f" 0 $? "${stops}poweroff;"; wait
reset 0 80; rm "$T/svc/docker" "$T/svc/flame-health"; flame-poweroff >/dev/null 2>&1
check "services not running are skipped" 0 $? "stop flame-watchdog.pmic;stop flame-watchdog;poweroff;"
reset 1 80; flame-poweroff -n > "$T/out" 2>&1; check "dry run changes nothing" 0 $? ""
grep -q "USB power:     connected" "$T/out" && grep -q "PMIC watchdog: armed" "$T/out" || { echo "FAIL dry run text"; cat "$T/out"; fail=1; }

reset 1 80; flame-poweroff -w 30 >/dev/null 2>&1 & f=$!; sleep 2
flame-poweroff >/dev/null 2>&1; check "second call refused" 1 $? ""
flame-poweroff -c >/dev/null; check "cancel" 0 $? ""
wait $f; check "cancelled call returns 130" 130 $? ""
flame-poweroff -c >/dev/null; check "cancel with nothing pending" 1 $? ""

# Lost SSH: the foreground part dies, the worker goes on
reset 1 80; flame-poweroff -w 30 >/dev/null 2>&1 & f=$!; sleep 2; kill -HUP $f; sleep 1
echo 0 > "$T/online"; sleep 5; check "SSH lost while waiting: still powers off" 0 0 "${stops}poweroff;"
pkill -f "tail -n .1 -f $T/" 2>/dev/null

[ "$fail" -eq 0 ] && echo "ALL PASS"
exit "$fail"
