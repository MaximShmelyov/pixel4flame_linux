#!/bin/sh
# SPDX-License-Identifier: MIT
# flame-chargectl: battery temperature guard for the always-plugged server.
#
# The kernel already caps the charger at CV 4.15 V / 1.0 A (DT battery node).
# This daemon follows the stock Pixel 4 charge table (google,chg-temp-limits
# 0/10/20/42/46/48/55 degC, CC limits below 4.2 V: 0.3C/0.5C/1.0C/0.8C/0.5C/0.3C)
# with lower currents for a 24/7 device, and stops charging outside 0..55 degC
# (charge_behaviour=inhibit-charge keeps the system on USB power). It raises
# alerts on overheating, USB power loss and low charge.
#
# Usage: flame-chargectl [--once]     (config: /etc/conf.d/flame-chargectl)
set -u
FLAME_TAG=flame-chargectl
. "${FLAME_LIB:-/usr/lib/flame/common.sh}"

: "${CHG:=/sys/class/power_supply/pm8150b-charger}"
: "${BAT:=/sys/class/power_supply/max1720x}"
: "${INTERVAL:=30}"
: "${STATUS_FILE:=/run/flame-chargectl.status}"
: "${HYST:=20}"                 # deci-degC hysteresis when cooling down
: "${FCC_COOL:=500000}"         # 0..10 degC
: "${FCC_WARM:=700000}"         # 42..48 degC
: "${FCC_HOT:=500000}"          # 48..55 degC
: "${T_ALERT:=500}"             # warning above 50 degC
: "${T_CRIT:=600}"              # critical alert above 60 degC
: "${T_POWEROFF:=620}"          # orderly poweroff above 62 degC (0 = never)
: "${CAP_ALERT:=30}"            # warning below 30 % while on battery
: "${CAP_POWEROFF:=8}"          # orderly poweroff below 8 % on battery (0 = never)

# zone <deci-degC> <previous zone>: hysteresis only when moving to a cooler zone
# Zones: 0 below 0, 1 0-10, 2 10-42, 3 42-48, 4 48-55, 5 above 55 degC
zone() {
	local t="$1" prev="$2" z
	if [ "$t" -lt 0 ]; then z=0
	elif [ "$t" -lt 100 ]; then z=1
	elif [ "$t" -lt 420 ]; then z=2
	elif [ "$t" -lt 480 ]; then z=3
	elif [ "$t" -lt 550 ]; then z=4
	else z=5
	fi
	# Going down from a hotter zone requires HYST below its lower bound
	if [ "$z" -lt "$prev" ] && [ "$prev" -ge 3 ]; then
		local bound
		case "$prev" in 3) bound=420 ;; 4) bound=480 ;; 5) bound=550 ;; esac
		[ "$t" -lt $((bound - HYST)) ] || z="$prev"
	fi
	# Going up from below 0 / 0-10 requires HYST above the upper bound
	if [ "$z" -gt "$prev" ] && [ "$prev" -le 1 ]; then
		local bound
		case "$prev" in 0) bound=0 ;; 1) bound=100 ;; esac
		[ "$t" -ge $((bound + HYST)) ] || z="$prev"
	fi
	echo "$z"
}

# policy <zone> <fcc_max>: "<behaviour> <fcc uA>"
policy() {
	case "$1" in
	0) echo "inhibit-charge $FCC_COOL" ;;
	1) echo "auto $FCC_COOL" ;;
	2) echo "auto $2" ;;
	3) echo "auto $FCC_WARM" ;;
	4) echo "auto $FCC_HOT" ;;
	5) echo "inhibit-charge $FCC_HOT" ;;
	esac
}

rd() { cat "$1" 2>/dev/null || echo "$2"; }

current_behaviour() {
	sed -n 's/.*\[\([a-z-]*\)\].*/\1/p' "$CHG/charge_behaviour" 2>/dev/null
}

prev_zone=2
prev_online=1
alerted_t=0
alerted_cap=0

step() {
	local t cap online vbat ibat fcc_max z want_beh want_fcc beh fcc
	t=$(rd "$BAT/temp" 250)
	cap=$(rd "$BAT/capacity" 50)
	vbat=$(rd "$BAT/voltage_now" 0)
	ibat=$(rd "$BAT/current_now" 0)
	online=$(rd "$CHG/online" 0)
	fcc_max=$(rd "$CHG/constant_charge_current_max" 1000000)

	z=$(zone "$t" "$prev_zone")
	set -- $(policy "$z" "$fcc_max")
	want_beh=$1
	want_fcc=$2
	[ "$want_fcc" -le "$fcc_max" ] || want_fcc=$fcc_max

	beh=$(current_behaviour)
	fcc=$(rd "$CHG/constant_charge_current" 0)
	if [ "$fcc" != "$want_fcc" ]; then
		echo "$want_fcc" > "$CHG/constant_charge_current" 2>/dev/null \
			|| flame_log warning "cannot set constant_charge_current=$want_fcc"
	fi
	if [ "$beh" != "$want_beh" ]; then
		echo "$want_beh" > "$CHG/charge_behaviour" 2>/dev/null \
			|| flame_log warning "cannot set charge_behaviour=$want_beh"
	fi
	if [ "$z" != "$prev_zone" ]; then
		flame_log notice "battery $((t / 10)).$((t % 10)) degC: zone $prev_zone -> $z, $want_beh, fcc ${want_fcc}uA"
	fi
	prev_zone=$z

	# Temperature alerts (re-armed when it cools below the alert level)
	if [ "$t" -ge "$T_CRIT" ] && [ "$alerted_t" -lt 2 ]; then
		flame_alert crit "battery at $((t / 10)) degC (critical >= $((T_CRIT / 10)))"
		alerted_t=2
	elif [ "$t" -ge "$T_ALERT" ] && [ "$alerted_t" -lt 1 ]; then
		flame_alert warning "battery at $((t / 10)) degC (>= $((T_ALERT / 10))), charging limited"
		alerted_t=1
	elif [ "$t" -lt $((T_ALERT - HYST)) ]; then
		alerted_t=0
	fi
	if [ "$T_POWEROFF" -gt 0 ] && [ "$t" -ge "$T_POWEROFF" ]; then
		flame_alert crit "battery at $((t / 10)) degC >= $((T_POWEROFF / 10)): powering off"
		poweroff
	fi

	# Power source alerts
	if [ "$online" != "$prev_online" ]; then
		if [ "$online" = 1 ]; then
			flame_alert info "USB power restored (battery ${cap}%)"
		else
			flame_alert warning "USB power lost, running on battery (${cap}%)"
		fi
		prev_online=$online
	fi
	if [ "$online" != 1 ]; then
		if [ "$cap" -lt "$CAP_ALERT" ] && [ "$alerted_cap" = 0 ]; then
			flame_alert warning "on battery and down to ${cap}%"
			alerted_cap=1
		fi
		if [ "$CAP_POWEROFF" -gt 0 ] && [ "$cap" -lt "$CAP_POWEROFF" ]; then
			flame_alert crit "on battery at ${cap}% < ${CAP_POWEROFF}%: powering off"
			poweroff
		fi
	else
		alerted_cap=0
	fi

	{
		echo "time=$(date +%s)"
		echo "battery_temp_decidegc=$t"
		echo "battery_capacity=$cap"
		echo "battery_voltage_uv=$vbat"
		echo "battery_current_ua=$ibat"
		echo "usb_online=$online"
		echo "zone=$z"
		echo "charge_behaviour=$want_beh"
		echo "constant_charge_current_ua=$want_fcc"
	} > "$STATUS_FILE.new" && mv -f "$STATUS_FILE.new" "$STATUS_FILE"
}

[ -n "${FLAME_SOURCE_ONLY:-}" ] && return 0
[ -f /etc/conf.d/flame-chargectl ] && . /etc/conf.d/flame-chargectl
if [ "${1:-}" = "--once" ]; then
	step
	exit 0
fi
flame_log info "started: interval ${INTERVAL}s, $CHG, $BAT"
while :; do
	step
	sleep "$INTERVAL"
done
