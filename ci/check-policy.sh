#!/bin/sh
# SPDX-License-Identifier: MIT
# Repository policy for a public repo: English only, no personal data.
# Checks every tracked file (or the files given as arguments) for:
#   - Cyrillic text
#   - addresses of private networks (192.168.0.0/16, 10.0.0.0/8) and MAC
#     addresses; 172.16.42.0/24 (the postmarketOS USB network) is allowed
#   - personal paths (Windows drives, /mnt/<drive>/, C:\Users)
#   - e-mail addresses outside the allowed list; upstream patches
#     (pmaports-overlay/**/0*.patch) are exempt, our patches (1*.patch)
#     must use a users.noreply.github.com address; maintainer lines that
#     APKBUILDs carry from pmaports are allowed
# Paths listed in ci/policy-allow.txt are skipped (temporary, until the
# documentation is rewritten). Usage: ci/check-policy.sh [file...]
set -u
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root" || exit 2
allow="ci/policy-allow.txt"
emails_ok='noreply@anthropic\.com|noreply@example\.invalid|@users\.noreply\.github\.com'
fail=0

report() { # <file> <what> <matches>
	echo "$1: $2"
	echo "$3" | head -5 | sed 's/^/    /'
	fail=1
}

skipped() {
	[ -r "$allow" ] || return 1
	grep -v '^#' "$allow" | grep -v '^$' | while read -r p; do
		case "$1" in $p) echo yes; break ;; esac
	done | grep -q yes
}

if [ $# -eq 0 ]; then set -- $(git ls-files); fi
for f in "$@"; do
	[ -f "$f" ] || continue
	case "$f" in "$allow"|ci/check-policy.sh) continue ;; esac
	skipped "$f" && continue
	# Binary files: nothing to check
	grep -Iq . "$f" 2>/dev/null || continue
	m=$(LC_ALL=C.UTF-8 grep -nP '[\x{0400}-\x{04FF}]' "$f" 2>/dev/null) && report "$f" "Cyrillic text" "$m"
	case "$f" in
	*/config-*|*.patch) ;;
	*)
		m=$(grep -nE '(^|[^0-9.])(192\.168|10)\.[0-9]{1,3}\.[0-9]{1,3}(\.[0-9]{1,3})?([^0-9.]|$)' "$f" |
			grep -E '(^|[^0-9.])(192\.168\.[0-9]{1,3}\.[0-9]{1,3}|10\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3})([^0-9.]|$)') &&
			report "$f" "private network address" "$m"
		m=$(grep -niE '(^|[^0-9a-f:])([0-9a-f]{2}:){5}[0-9a-f]{2}([^0-9a-f:]|$)' "$f") &&
			report "$f" "MAC address" "$m"
		;;
	esac
	# A drive path with a real directory name; "/mnt/c/..." as a placeholder is fine
	m=$(grep -nE '(^|[^A-Za-z0-9\])[A-Za-z]:[\][A-Za-z]|[A-Za-z]:/Users/|/mnt/[a-z]/[A-Za-z]' "$f") && report "$f" "personal path" "$m"
	case "$f" in
	pmaports-overlay/*/0*.patch) ;;
	*)
		# Upstream maintainer lines that APKBUILDs carry from pmaports
		m=$(grep -nE '@' "$f" | grep -vE '^[0-9]+:(# (Co-)?Maintainer:|# Contributor:|maintainer=")' |
			grep -oE '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' | grep -vE "$emails_ok") &&
			report "$f" "e-mail address" "$m"
		;;
	esac
done
[ "$fail" -eq 0 ] && echo "policy: ok"
exit "$fail"
