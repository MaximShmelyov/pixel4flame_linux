#!/bin/sh
# SPDX-License-Identifier: MIT
# flame-alert: raise a flame alert from the shell, for tests, cron jobs or
# container health checks. It goes to syslog and to every hook in
# /etc/flame/alert.d.
#
# Usage: flame-alert <info|warning|crit> <message>
FLAME_TAG="${FLAME_TAG:-flame-alert}"
. /usr/lib/flame/common.sh
case "${1:-}" in
info | warning | crit) ;;
*)
	echo "usage: flame-alert <info|warning|crit> <message>" >&2
	exit 2
	;;
esac
[ $# -ge 2 ] || exit 2
flame_alert "$1" "$2"
