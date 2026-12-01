#!/bin/sh
# SPDX-License-Identifier: MIT
# Put the project's package signing key where pmbootstrap looks for it,
# before the first build. pmbootstrap then signs every package and the
# APKINDEX with it, trusts it in its chroots and copies the public key into
# the image (pmb/build/init.py, pmb/chroot/init.py, pmb/install/_install.py).
# Env: PMB_WORK, ABUILD_KEY_NAME (e.g. pixel4flame-1a2b3c4d.rsa),
#      ABUILD_PRIVKEY (PEM, from a CI secret; never printed).
# Without ABUILD_PRIVKEY nothing happens: pmbootstrap generates a throwaway
# key and the build is a development build, not a release.
set -eu

: "${PMB_WORK:?}"
if [ -z "${ABUILD_PRIVKEY:-}" ]; then
	echo "warning: no ABUILD_PRIVKEY; packages get a throwaway key (development build)"
	exit 0
fi
name="${ABUILD_KEY_NAME:?set ABUILD_KEY_NAME to the key file name, e.g. pixel4flame-1a2b3c4d.rsa}"
case "$name" in *.rsa) ;; *) echo "error: ABUILD_KEY_NAME must end in .rsa" >&2; exit 1 ;; esac

# pmbootstrap runs abuild as uid 12345 (pmos) inside its chroots
uid=12345
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
umask 077
printf '%s\n' "$ABUILD_PRIVKEY" > "$tmp/$name"
openssl rsa -in "$tmp/$name" -pubout -out "$tmp/$name.pub" 2>/dev/null ||
	{ echo "error: ABUILD_PRIVKEY is not an RSA private key" >&2; exit 1; }
{
	echo "PACKAGER_PRIVKEY=\"/home/pmos/.abuild/$name\""
	# The packager field of the release packages (otherwise "Unknown")
	echo "PACKAGER=\"${ABUILD_PACKAGER:-Maxim Shmelov <44088735+MaximShmelyov@users.noreply.github.com>}\""
} > "$tmp/abuild.conf"

sudo mkdir -p "$PMB_WORK/config_abuild" "$PMB_WORK/config_apk_keys"
sudo install -m 600 -o $uid -g $uid "$tmp/$name" "$PMB_WORK/config_abuild/$name"
sudo install -m 644 -o $uid -g $uid "$tmp/$name.pub" "$PMB_WORK/config_abuild/$name.pub"
sudo install -m 644 -o $uid -g $uid "$tmp/abuild.conf" "$PMB_WORK/config_abuild/abuild.conf"
sudo install -m 644 "$tmp/$name.pub" "$PMB_WORK/config_apk_keys/$name.pub"
echo "signing key: $name ($(sha256sum < "$tmp/$name.pub" | cut -c1-16) public)"
