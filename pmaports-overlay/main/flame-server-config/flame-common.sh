# SPDX-License-Identifier: MIT
# Shared helpers for the flame-* tools (sourced, POSIX sh / busybox).

# flame_log <prio> <message>: syslog (logbookd keeps it in RAM) and stderr
flame_log() {
	logger -t "${FLAME_TAG:-flame}" -p "daemon.$1" -- "$2" 2>/dev/null || true
	echo "${FLAME_TAG:-flame}: $2" >&2
}

# flame_alert <info|warning|crit> <message>: log, then run every executable
# hook in /etc/flame/alert.d with "<severity> <tag> <message>" (for example
# a curl to ntfy or Home Assistant). Hooks run in the background, 30 s max.
flame_alert() {
	local sev="$1" msg="$2" prio hook
	case "$sev" in
	crit) prio=crit ;;
	warning) prio=warning ;;
	*) prio=info ;;
	esac
	flame_log "$prio" "ALERT[$sev] $msg"
	for hook in "${FLAME_ALERT_DIR:-/etc/flame/alert.d}"/*; do
		[ -x "$hook" ] || continue
		( timeout 30 "$hook" "$sev" "${FLAME_TAG:-flame}" "$msg" >/dev/null 2>&1 & )
	done
}
