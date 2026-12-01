#!/bin/sh
# SPDX-License-Identifier: MIT
# Non-interactive pmbootstrap wrapper for the build scripts.
# Env: PMB_DIR (pmbootstrap checkout), PMAPORTS_DIR, PMB_WORK,
#      PMB_CONFIG (optional, default ~/.config/pmbootstrap_flame.cfg).
# Image settings (optional, used by 'install'): PMB_HOSTNAME, PMB_USER,
#      PMB_TIMEZONE, PMB_SSH_KEY_GLOB (public keys to authorize on the device).
# The config file is owned by this script and rewritten on every run, so it
# never touches a user's own ~/.config/pmbootstrap_v3.cfg.
set -e  # also when invoked as 'sh script', where the shebang flag is ignored

: "${PMB_DIR:?}" "${PMAPORTS_DIR:?}" "${PMB_WORK:?}"
cfg="${PMB_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/pmbootstrap_flame.cfg}"

mkdir -p "$(dirname "$cfg")" "$PMB_WORK"
# Every build script goes through here, so fetch pmbootstrap here too
if [ ! -d "$PMB_DIR/.git" ]; then
	git clone -q --depth 1 --branch "${PMBOOTSTRAP_REF:-3.12.1}" \
		https://gitlab.postmarketos.org/postmarketOS/pmbootstrap.git "$PMB_DIR"
fi
{
	echo "[pmbootstrap]"
	echo "aports = $PMAPORTS_DIR"
	echo "work = $PMB_WORK"
	echo "device = google-flame"
	echo "ui = none"
	# Explicit: for ui=none pmbootstrap 3.12 defaults to systemd, because
	# postmarketos-ui-none does not exist (pmb/config/other.py)
	echo "service_manager = ${PMB_SERVICE_MANAGER:-openrc}"
	echo "auto_zap_misconfigured_chroots = yes"
	[ -z "$PMB_HOSTNAME" ] || echo "hostname = $PMB_HOSTNAME"
	[ -z "$PMB_USER" ] || echo "user = $PMB_USER"
	[ -z "$PMB_TIMEZONE" ] || echo "timezone = $PMB_TIMEZONE"
	if [ -n "$PMB_SSH_KEY_GLOB" ]; then
		echo "ssh_keys = True"
		echo "ssh_key_glob = $PMB_SSH_KEY_GLOB"
	fi
} > "$cfg"

if [ ! -e "$PMB_WORK/version" ]; then
	python3 -c "import sys; sys.path.insert(0, '$PMB_DIR'); import pmb.config; print(pmb.config.work_version)" \
		> "$PMB_WORK/version"
fi

# Reproducible builds. pmbootstrap copies each APKBUILD into the build dir
# without its mtime (pmb/build/other.py, cp -rL) and abuild, finding it
# outside git, takes SOURCE_DATE_EPOCH from that mtime: the build time
# (abuild 3.18, set_source_date). abuild keeps a value it read from
# ~/.abuild/abuild.conf, which is $PMB_WORK/config_abuild/abuild.conf, so
# put the time of this repo's last commit there. pmbootstrap creates the
# file (with the signing key) in build_init.
root="$(cd "$(dirname "$0")/.." && pwd)"
epoch="${SOURCE_DATE_EPOCH:-$(git -C "$root" log -1 --format=%ct)}"
conf="$PMB_WORK/config_abuild/abuild.conf"
if [ ! -f "$conf" ]; then
	python3 "$PMB_DIR/pmbootstrap.py" -c "$cfg" -y -q build_init
fi
if ! grep -qx "SOURCE_DATE_EPOCH=$epoch" "$conf"; then
	sudo sed -i '/^SOURCE_DATE_EPOCH=/d' "$conf"
	echo "SOURCE_DATE_EPOCH=$epoch" | sudo tee -a "$conf" >/dev/null
fi

exec python3 "$PMB_DIR/pmbootstrap.py" -c "$cfg" -y "$@"
