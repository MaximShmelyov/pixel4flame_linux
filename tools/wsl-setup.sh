#!/bin/sh
# SPDX-License-Identifier: MIT
# One-time WSL host setup for building this project with pmbootstrap.
# Run from Windows as WSL root (no sudo password involved):
#   wsl -d Ubuntu -u root -- sh <repo>/tools/wsl-setup.sh <wsl-user>
# where <repo> is this checkout as WSL sees it (/mnt/c/... for C:...)
#
# - installs the host packages pmbootstrap and the CI scripts need
# - grants <wsl-user> passwordless sudo: pmbootstrap calls sudo for every
#   chroot/mount operation and cannot answer a password prompt
# Undo: rm /etc/sudoers.d/90-<wsl-user>-nopasswd
set -e  # also when invoked as 'sh script', where the shebang flag is ignored

user="${1:?usage: $0 <wsl-user>}"
[ "$(id -u)" = 0 ] || { echo "error: run as root (wsl -u root)" >&2; exit 1; }
id "$user" >/dev/null

apt-get update -qq
apt-get install -y -qq --no-install-recommends \
	ca-certificates git kpartx openssl procps python3 device-tree-compiler

# Validate before installing: a broken sudoers file locks sudo out entirely.
# Files with a dot in their name are ignored by sudo's includedir.
rule="/etc/sudoers.d/90-$user-nopasswd"
printf '%s ALL=(ALL) NOPASSWD: ALL\n' "$user" > "$rule.tmp"
chmod 0440 "$rule.tmp"
visudo -cf "$rule.tmp"
mv "$rule.tmp" "$rule"

su - "$user" -c 'sudo -n true' && echo "OK: passwordless sudo works for $user ($rule)"
