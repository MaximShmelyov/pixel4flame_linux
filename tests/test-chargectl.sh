#!/bin/sh
# SPDX-License-Identifier: MIT
# Host-side test of flame-chargectl's zone/policy logic against a fake sysfs.
# Usage: sh tests/test-chargectl.sh   (POSIX sh; runs in WSL or on the device)
set -u
root="$(cd "$(dirname "$0")/.." && pwd)"
pkg="$root/pmaports-overlay/main/flame-server-config"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

CHG="$tmp/chg"; BAT="$tmp/bat"
mkdir -p "$CHG" "$BAT" "$tmp/alert.d"
echo "[auto] inhibit-charge force-discharge" > "$CHG/charge_behaviour"
echo 1000000 > "$CHG/constant_charge_current"
echo 1000000 > "$CHG/constant_charge_current_max"
echo 1 > "$CHG/online"
echo 250 > "$BAT/temp"; echo 70 > "$BAT/capacity"
echo 4150000 > "$BAT/voltage_now"; echo -100000 > "$BAT/current_now"
printf '#!/bin/sh\necho "$1 $3" >> %s/alerts\n' "$tmp" > "$tmp/alert.d/record"
chmod +x "$tmp/alert.d/record"

export CHG BAT STATUS_FILE="$tmp/status" FLAME_ALERT_DIR="$tmp/alert.d"
export FLAME_LIB="$pkg/flame-common.sh" FLAME_SOURCE_ONLY=1
# shellcheck disable=SC1090
. "$pkg/flame-chargectl.sh"
poweroff() { echo poweroff >> "$tmp/alerts"; }
logger() { :; }

fail=0
expect() { # <temp deci-degC> <behaviour> <fcc>
	echo "$1" > "$BAT/temp"
	step 2>/dev/null
	sleep 0.1
	local beh fcc
	beh=$(cat "$CHG/charge_behaviour"); fcc=$(cat "$CHG/constant_charge_current")
	case "$beh" in *"[$2]"*|"$2") ;; *) echo "FAIL t=$1: behaviour '$beh' want '$2'"; fail=1; return ;; esac
	[ "$fcc" = "$3" ] || { echo "FAIL t=$1: fcc $fcc want $3"; fail=1; return; }
	echo "ok   t=$1 -> $2 $3 (zone $prev_zone)"
}

expect 250 auto 1000000          # normal
expect 430 auto 700000           # 43.0: warm
expect 410 auto 700000           # 41.0: still warm (hysteresis 2 degC)
expect 395 auto 1000000          # 39.5: back to normal
expect 490 auto 500000           # 49.0: hot
expect 560 inhibit-charge 500000 # 56.0: stop charging, system on USB
expect 540 inhibit-charge 500000 # 54.0: hysteresis keeps it stopped
expect 520 auto 500000           # 52.0: resume at the hot rate
expect 50 auto 500000            # 5.0: cool
expect 110 auto 500000           # 11.0: hysteresis, still cool
expect 130 auto 1000000          # 13.0: normal
expect -10 inhibit-charge 500000 # -1.0: too cold
expect 15 inhibit-charge 500000  # 1.5: hysteresis keeps it stopped
expect 30 auto 500000            # 3.0: cool again

# Alerts: overheating, critical, poweroff; USB power loss and low charge
: > "$tmp/alerts"
expect 510 auto 500000
expect 605 inhibit-charge 500000
expect 625 inhibit-charge 500000
echo 0 > "$CHG/online"; echo 25 > "$BAT/capacity"
expect 250 auto 1000000
echo 5 > "$BAT/capacity"
expect 250 auto 1000000
sleep 0.5
for want in "warning battery at 51" "crit battery at 60" "crit battery at 62 degC >= 62: powering off" \
	"warning USB power lost" "warning on battery and down to 25%" "crit on battery at 5%"; do
	grep -q "$want" "$tmp/alerts" && echo "ok   alert: $want" || { echo "FAIL alert missing: $want"; fail=1; }
done
[ "$(grep -c '^poweroff$' "$tmp/alerts")" -ge 2 ] && echo "ok   poweroff requested (heat, low charge)" \
	|| { echo "FAIL poweroff not requested"; fail=1; }
grep -q "^zone=" "$STATUS_FILE" && echo "ok   status file written" || { echo "FAIL no status file"; fail=1; }

[ "$fail" = 0 ] && echo "ALL PASS" || echo "SOME FAILED"
exit "$fail"
