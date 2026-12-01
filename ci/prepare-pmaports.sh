#!/bin/sh
# SPDX-License-Identifier: MIT
# Fetch pmaports at the pinned branch/commit and copy this repo's overlay on top.
# Usage: ci/prepare-pmaports.sh <target-dir>
# The pin lives in pmaports-overlay/pmaports.pin (branch, commit, main_commit).
set -e  # also when invoked as 'sh script', where the shebang flag is ignored

target="${1:?usage: $0 <target-dir>}"
root="$(cd "$(dirname "$0")/.." && pwd)"
pin="$root/pmaports-overlay/pmaports.pin"
url="${PMAPORTS_URL:-https://gitlab.postmarketos.org/postmarketOS/pmaports.git}"

pin_get() {
	value="$(sed -n "s/^$1=//p" "$pin" | tr -d '[:space:]')"
	[ -n "$value" ] || { echo "error: '$1' missing in $pin" >&2; exit 1; }
	echo "$value"
}
branch="$(pin_get branch)"
commit="$(pin_get commit)"
main_commit="$(pin_get main_commit)"

if [ ! -d "$target/.git" ]; then
	git init -q "$target"
	git -C "$target" remote add origin "$url"
fi

# pmbootstrap reads channels.cfg via 'git show origin/main:channels.cfg';
# stable branches don't carry it, so pin origin/main to a main commit
git -C "$target" fetch -q --depth 1 origin "$main_commit"
git -C "$target" update-ref refs/remotes/origin/main FETCH_HEAD

git -C "$target" fetch -q --depth 1 origin "$commit"
git -C "$target" update-ref "refs/remotes/origin/$branch" FETCH_HEAD
git -C "$target" checkout -q --force -B "$branch" FETCH_HEAD
git -C "$target" clean -qfdx

# Overlay: every package dir in pmaports-overlay replaces the upstream one;
# an optional private/pmaports tree with local packages, kept outside the
# repository, goes on top as well
for overlay in "$root/pmaports-overlay" "$root/private/pmaports"; do
	[ -d "$overlay" ] || continue
	for apkbuild in $(cd "$overlay" && find . -name APKBUILD); do
		pkgdir="$(dirname "$apkbuild")"
		rm -rf "${target:?}/$pkgdir"
		mkdir -p "$target/$pkgdir"
		cp -a "$overlay/$pkgdir/." "$target/$pkgdir/"
		echo "overlay: $pkgdir"
	done
done

channel="$(sed -n 's/^channel=//p' "$target/pmaports.cfg")"
echo "pmaports $branch at $(git -C "$target" rev-parse --short HEAD) (channel $channel) with overlay applied"
