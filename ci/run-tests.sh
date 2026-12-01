#!/bin/sh
# SPDX-License-Identifier: MIT
# Run every host-side test. Usage: ci/run-tests.sh   (as root: the
# poweroff and setup tests need it; CI runs it with sudo)
# Each test runs under dash and, when present, busybox ash, the shell
# on the phone.
set -u
root="$(cd "$(dirname "$0")/.." && pwd)"
fail=0

run() { # <name> <shell> <args...>
	local name="$1" sh="$2" out
	shift 2
	if out=$("$sh" "$@" 2>&1); then
		echo "PASS $name ($sh)"
	else
		echo "FAIL $name ($sh)"
		echo "$out" | sed 's/^/    /'
		fail=1
	fi
}

shells="dash"
command -v busybox >/dev/null 2>&1 && shells="$shells busybox-ash"
for s in $shells; do
	case "$s" in
	busybox-ash) sh="$root/ci/.busybox-ash"; printf '#!/bin/sh\nexec busybox ash "$@"\n' > "$sh"; chmod +x "$sh" ;;
	*) sh="$s" ;;
	esac
	run chargectl "$sh" "$root/tests/test-chargectl.sh"
	run poweroff "$sh" "$root/tests/test-poweroff.sh"
	run flame-setup "$sh" "$root/tests/test-flame-setup.sh"
	# Local additions kept outside the repository: private/tests/run.sh
	# calls run() for its own tests
	[ ! -r "$root/private/tests/run.sh" ] || . "$root/private/tests/run.sh"
done
rm -f "$root/ci/.busybox-ash"
[ "$fail" -eq 0 ] && echo "ALL TESTS PASS"
exit "$fail"
