#!/bin/sh
# SPDX-License-Identifier: MIT
# Run shellcheck on every tracked shell script: *.sh and files whose first line
# runs sh, ash or openrc-run (init scripts, package hooks, periodic jobs).
# Errors fail; warnings are listed (SEVERITY=warning makes them fail too).
set -u
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root" || exit 2
files=""
for f in $(git ls-files); do
	[ -f "$f" ] || continue
	case "$f" in
	*.sh) files="$files $f" ;;
	*.patch|*.md|*.py|*.yml|*.txt) ;;
	*) head -n 1 "$f" | grep -qE '^#!.*/(sh|ash|openrc-run)( |$)' && files="$files $f" ;;
	esac
done
# openrc-run scripts are sh with variables that openrc reads (SC2034);
# "local" is in dash and busybox ash, the shells all of this runs under (SC3043)
# shellcheck disable=SC2086
shellcheck -s sh -S "${SEVERITY:-error}" -e SC2034,SC3043 $files || exit 1
# shellcheck disable=SC2086
shellcheck -s sh -S warning -e SC2034,SC3043 -f gcc $files | sed 's/^/note: /' | head -100
echo "shellcheck: $(echo $files | wc -w) files, no errors"
