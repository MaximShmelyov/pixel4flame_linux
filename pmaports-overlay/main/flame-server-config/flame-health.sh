#!/bin/sh
# SPDX-License-Identifier: MIT
# flame-health: let the hardware watchdogs fire when the system is alive
# enough to pet them but no longer usable.
#
# busybox watchdog (flame-watchdog, flame-watchdog.pmic) pets as long as its
# own process runs. On 2026-11-22 a boot hung with the petters alive: no
# Wi-Fi, no USB network, no reset for 15 minutes. This loop checks the
# system every INTERVAL seconds and, on a sustained failure, kills both
# petters with SIGKILL. The watchdogs stay armed (no magic close) and reset
# the board after their timeouts (APSS 30 s, PMIC 60 s).
#
# Checks run as background children with a deadline, so a check stuck in
# the kernel (D state) counts as a failure instead of blocking this loop:
#   local: sshd answers its banner on 127.0.0.1:22, and a small file on the
#          root file system can be written and fsync'ed
#   net:   wlan0 has an IPv4 address and the default gateway answers ping
# Local failures for LOCAL_FAILS rounds in a row trip the watchdogs. A
# network failure first restarts iwd (after NET_RESTART_AFTER seconds), then
# trips the watchdogs (after NET_REBOOT_AFTER seconds), but only if the
# network was healthy at least once in this boot: with the router off, the
# phone reboots once, not in a loop.
#
# Wi-Fi group frames: on 2026-12-03 a boot received no broadcast or
# multicast frames on wlan0 (ath10k "failed to install key", -110). The
# gateway ping still worked, but peers that start with ARP could not reach
# the phone; a reboot fixed it. An nftables netdev counter (table
# netdev flame_health, added here, again after an nftables reload) counts
# them; while the network check passes and the count stays still, an alert
# goes out after BCAST_ALERT_AFTER seconds and the watchdogs are tripped
# after BCAST_REBOOT_AFTER, unless the previous boot ended that way (then
# only an alert: no reboot loop).
#
# Test: touch /run/flame-health.fail makes the local check fail.

. /usr/lib/flame/common.sh
FLAME_TAG=flame-health
# openrc does not export conf.d values to the daemon
[ ! -r /etc/conf.d/flame-health ] || . /etc/conf.d/flame-health

INTERVAL="${INTERVAL:-30}"
DEADLINE="${DEADLINE:-20}"
LOCAL_FAILS="${LOCAL_FAILS:-4}"
NET_RESTART_AFTER="${NET_RESTART_AFTER:-300}"
NET_REBOOT_AFTER="${NET_REBOOT_AFTER:-900}"
NET_IF="${NET_IF:-wlan0}"
BCAST_ALERT_AFTER="${BCAST_ALERT_AFTER:-900}"
BCAST_REBOOT_AFTER="${BCAST_REBOOT_AFTER:-1800}"
PETTERS="${PETTERS:-flame-watchdog flame-watchdog.pmic}"
RUN="${FLAME_HEALTH_RUN:-/run/flame-health}"
STAMP="${FLAME_HEALTH_STAMP:-/var/lib/flame/health.stamp}"
BCAST_MARK="${STAMP%/*}/health-bcast-reboot"

kmsg() {
	# /dev/kmsg does not block on a stuck file system or syslog
	echo "<$1>flame-health: $2" > /dev/kmsg 2>/dev/null
}

check_local() {
	[ ! -e /run/flame-health.fail ] || return 1
	timeout 10 nc 127.0.0.1 22 </dev/null 2>/dev/null | head -c 4 |
		grep -q '^SSH-' || return 1
	date +%s > "$STAMP.new" && fsync "$STAMP.new" && mv -f "$STAMP.new" "$STAMP"
}

check_net() {
	local gw
	ip -4 -o addr show "$NET_IF" 2>/dev/null | grep -q ' inet ' || return 1
	gw=$(ip -4 route show default 2>/dev/null | awk '{print $3; exit}')
	[ -n "$gw" ] || return 1
	ping -c 1 -W 3 "$gw" >/dev/null 2>&1 || ping -c 1 -W 3 "$gw" >/dev/null 2>&1
}

# Group-addressed frames received on NET_IF (empty: no counter yet)
bcast_count() {
	timeout 10 nft list chain netdev flame_health rx 2>/dev/null |
		sed -n 's/.*counter packets \([0-9]*\).*/\1/p' | head -n 1
}

bcast_setup() {
	timeout 10 nft -f - 2>/dev/null <<-EOF
	table netdev flame_health {
		chain rx {
			type filter hook ingress device "$NET_IF" priority 0; policy accept;
			meta pkttype { broadcast, multicast } counter
		}
	}
	EOF
}

# run_check <name>: start check_<name> in the background unless the last one
# is still running (then it stays "stuck")
run_check() {
	local pid
	pid=$(cat "$RUN/$1.pid" 2>/dev/null)
	if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
		echo stuck > "$RUN/$1.result"
		return
	fi
	rm -f "$RUN/$1.result"
	( if "check_$1"; then echo ok; else echo fail; fi > "$RUN/$1.result" ) &
	echo $! > "$RUN/$1.pid"
}

result() {
	cat "$RUN/$1.result" 2>/dev/null || echo timeout
}

trip() {
	local s pid
	kmsg 2 "$1; killing the watchdog petters, the board resets"
	flame_alert crit "$1; letting the hardware watchdog reset the board" &
	sleep 5
	sync &
	for s in $PETTERS; do
		pid=$(cat "/run/$s.pid" 2>/dev/null) || continue
		kill -KILL "$pid" 2>/dev/null
	done
	# Nothing left to do: the watchdogs fire after their timeouts
	while :; do sleep 60; done
}

mkdir -p "$RUN" "${STAMP%/*}"
lfail=0 net_seen=0 net_down=0 net_restarted=0
bcast_last="" bcast_quiet=0 bcast_alerted=0 bcast_rebooted=0
# The previous boot was reset for missing group frames: this one only alerts
if [ -e "$BCAST_MARK" ]; then
	bcast_rebooted=1
	rm -f "$BCAST_MARK"
fi
flame_log info "started: interval ${INTERVAL}s, local trip after $LOCAL_FAILS failures, network ${NET_RESTART_AFTER}s/${NET_REBOOT_AFTER}s, Wi-Fi group frames ${BCAST_ALERT_AFTER}s/${BCAST_REBOOT_AFTER}s"
while :; do
	run_check local
	run_check net
	sleep "$DEADLINE"
	l=$(result local) n=$(result net)

	if [ "$l" = ok ]; then
		[ "$lfail" -eq 0 ] || flame_log info "local check ok again after $lfail failures"
		lfail=0
	else
		lfail=$((lfail + 1))
		kmsg 4 "local check $l ($lfail/$LOCAL_FAILS)"
		[ "$lfail" -lt "$LOCAL_FAILS" ] ||
			trip "local check failed $lfail times in a row (sshd banner or root fs write)"
	fi

	if [ "$n" = ok ]; then
		[ "$net_down" -eq 0 ] || flame_log notice "network ok again after ${net_down}s"
		net_seen=1 net_down=0 net_restarted=0
		if [ "$BCAST_ALERT_AFTER" -gt 0 ] || [ "$BCAST_REBOOT_AFTER" -gt 0 ]; then
			c=$(bcast_count)
			if [ -z "$c" ]; then
				bcast_setup
				c=$(bcast_count)
			fi
			if [ -z "$c" ] || [ "$c" != "$bcast_last" ]; then
				[ "$bcast_alerted" -eq 0 ] ||
					flame_log notice "Wi-Fi group frames arrive again after ${bcast_quiet}s"
				bcast_last="$c" bcast_quiet=0 bcast_alerted=0
			else
				bcast_quiet=$((bcast_quiet + INTERVAL))
				if [ "$BCAST_ALERT_AFTER" -gt 0 ] && [ "$bcast_alerted" -eq 0 ] &&
					[ "$bcast_quiet" -ge "$BCAST_ALERT_AFTER" ]; then
					bcast_alerted=1
					flame_alert warning "no broadcast or multicast frames on $NET_IF for ${bcast_quiet}s: new peers cannot reach the phone (ARP); a reboot fixes it"
				fi
				if [ "$BCAST_REBOOT_AFTER" -gt 0 ] && [ "$bcast_quiet" -ge "$BCAST_REBOOT_AFTER" ]; then
					if [ "$bcast_rebooted" -eq 0 ]; then
						date +%s > "$BCAST_MARK"
						trip "no broadcast or multicast frames on $NET_IF for ${bcast_quiet}s"
					elif [ "$bcast_alerted" -lt 2 ]; then
						bcast_alerted=2
						flame_alert crit "still no broadcast or multicast frames on $NET_IF after ${bcast_quiet}s; not rebooting again (the previous boot ended the same way)"
					fi
				fi
			fi
		fi
	elif [ "$net_seen" -eq 1 ]; then
		net_down=$((net_down + INTERVAL))
		[ $((net_down % 300)) -ne 0 ] || kmsg 4 "network check $n for ${net_down}s"
		if [ "$NET_RESTART_AFTER" -gt 0 ] && [ "$net_restarted" -eq 0 ] &&
			[ "$net_down" -ge "$NET_RESTART_AFTER" ]; then
			net_restarted=1
			flame_log warning "network down for ${net_down}s; restarting iwd"
			( timeout 60 rc-service iwd restart >/dev/null 2>&1 & )
		fi
		if [ "$NET_REBOOT_AFTER" -gt 0 ] && [ "$net_down" -ge "$NET_REBOOT_AFTER" ]; then
			trip "network ($NET_IF, gateway ping) down for ${net_down}s"
		fi
	fi
	sleep $((INTERVAL - DEADLINE))
done
