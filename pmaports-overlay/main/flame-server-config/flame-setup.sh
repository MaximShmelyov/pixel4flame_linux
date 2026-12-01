#!/bin/sh
# SPDX-License-Identifier: MIT
# flame-setup: first-boot setup of the google-flame server image, and later
# changes to the same settings. Run as root: sudo flame-setup
#
#   flame-setup                    ask for each setting (Enter keeps it)
#   flame-setup --status           show the current settings
#   flame-setup [options]          change only what is given:
#     --ssh-key KEY|FILE           add an SSH public key for the login user
#     --hostname NAME
#     --timezone AREA/CITY         e.g. Europe/Berlin, UTC
#     --wifi-country CC            Wi-Fi regulatory domain: the two-letter
#                                  country code where the phone runs (ISO
#                                  3166-1, e.g. DE), 00 for the world
#                                  domain; fully applied at the next boot
#     --wifi SSID                  passphrase from FLAME_WIFI_PASSPHRASE,
#                                  or asked; empty for an open network
#     --sudo-nopasswd yes|no       sudo without a password for the login user
#     --docker-group yes|no        docker without sudo (root-equivalent)
#     --usb-password yes|no        password login over the USB cable
#     --force                      allow --usb-password no without an SSH key
#
# The image allows password login only over USB (the phone is 172.16.42.1)
# and has no SSH key. Add a key, check that it works, then turn the
# password login off.
set -u

# FLAME_ROOT: a directory standing in for / (tests). Live actions (hostname,
# sshd reload, Wi-Fi wait) only run on the real root.
R="${FLAME_ROOT:-}"
LOGIN="${FLAME_USER:-user}"
USB_PW_TEMPLATE="$R/usr/share/flame-server-config/sshd-usb-password.conf"
USB_PW_CONF="$R/etc/ssh/sshd_config.d/90-flame-usb-password.conf"
NOPASSWD="$R/etc/sudoers.d/90-flame-nopasswd"
IWD_DIR="$R/var/lib/iwd"
REGDOM_CONF="$R/etc/modprobe.d/flame-wifi-country.conf"
ZONEINFO="$R/usr/share/zoneinfo"
WIFI_IF="${FLAME_WIFI_IF:-wlan0}"

die() {
	echo "flame-setup: $1" >&2
	exit 1
}

live() {
	[ -z "$R" ]
}

# passwd field <n> of the login user
pw_field() {
	awk -F: -v u="$LOGIN" -v n="$1" '$1 == u { print $n }' "$R/etc/passwd"
}

keys_file() {
	echo "$R$(pw_field 6)/.ssh/authorized_keys"
}

key_count() {
	local n
	n=$(grep -cE '^(ssh-|ecdsa-|sk-)' "$(keys_file)" 2>/dev/null)
	echo "${n:-0}"
}

# --- SSH key -----------------------------------------------------------

set_key() {
	local input="$1" key tmp f d
	if [ -f "$input" ]; then
		key=$(grep -E '^(ssh-|ecdsa-|sk-)' "$input" | head -n 1)
	else
		key="$input"
	fi
	tmp=$(mktemp)
	echo "$key" > "$tmp"
	if ! ssh-keygen -l -f "$tmp" >/dev/null 2>&1; then
		rm -f "$tmp"
		die "not an SSH public key: $(printf %.20s "$key")..."
	fi
	rm -f "$tmp"
	f=$(keys_file)
	d=${f%/*}
	mkdir -p "$d"
	if grep -qxF "$key" "$f" 2>/dev/null; then
		echo "SSH key: already there"
	else
		echo "$key" >> "$f"
		echo "SSH key: added for $LOGIN"
	fi
	chmod 700 "$d"
	chmod 600 "$f"
	chown -R "$(pw_field 3):$(pw_field 4)" "$d"
}

# --- hostname ----------------------------------------------------------

set_hostname() {
	local h="$1" line
	echo "$h" | grep -qE '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$' \
		|| die "hostname: lower-case letters, digits and '-', 1-63 characters"
	echo "$h" > "$R/etc/hostname"
	line=$(printf '127.0.0.1\t%s localhost.localdomain localhost' "$h")
	if grep -q '^127\.0\.0\.1[[:space:]]' "$R/etc/hosts" 2>/dev/null; then
		sed -i "s/^127\.0\.0\.1[[:space:]].*/$line/" "$R/etc/hosts"
	else
		echo "$line" >> "$R/etc/hosts"
	fi
	! live || hostname "$h"
	echo "hostname: $h"
}

cur_hostname() {
	cat "$R/etc/hostname" 2>/dev/null
}

# --- time zone ---------------------------------------------------------

set_timezone() {
	local tz="$1"
	case "$tz" in
	"" | /* | *..* | *[!A-Za-z0-9_+/-]*) die "time zone: not a zone name: $tz" ;;
	esac
	[ -f "$ZONEINFO/$tz" ] || die "time zone: unknown zone $tz (see /usr/share/zoneinfo)"
	ln -sf "/usr/share/zoneinfo/$tz" "$R/etc/localtime"
	echo "time zone: $tz"
}

cur_timezone() {
	local t
	t=$(readlink "$R/etc/localtime" 2>/dev/null) || {
		echo UTC
		return
	}
	echo "${t#*/zoneinfo/}"
}

# --- Wi-Fi (iwd) -------------------------------------------------------

# iwd's file name for a network: the SSID itself when it is plain,
# otherwise "=" and the SSID in hex
iwd_name() {
	if echo "$1" | grep -qE '^[A-Za-z0-9 _-]+$'; then
		echo "$1"
	else
		printf '=%s' "$(printf %s "$1" | od -An -tx1 | tr -d ' \n')"
	fi
}

set_wifi() {
	local ssid="$1" pass="$2" name f n
	n=$(printf %s "$ssid" | wc -c)
	[ "$n" -ge 1 ] && [ "$n" -le 32 ] || die "Wi-Fi: the network name must be 1-32 bytes"
	case "$pass" in
	*'
'*) die "Wi-Fi: the passphrase must be one line" ;;
	esac
	n=$(printf %s "$pass" | wc -c)
	[ "$n" -eq 0 ] || { [ "$n" -ge 8 ] && [ "$n" -le 63 ]; } \
		|| die "Wi-Fi: a WPA passphrase has 8-63 characters"
	name=$(iwd_name "$ssid")
	mkdir -p "$IWD_DIR"
	chmod 700 "$IWD_DIR"
	if [ -n "$pass" ]; then
		f="$IWD_DIR/$name.psk"
		(
			umask 077
			printf '[Security]\nPassphrase=%s\n' "$pass" > "$f"
		)
	else
		f="$IWD_DIR/$name.open"
		(
			umask 077
			printf '[Settings]\nAutoConnect=true\n' > "$f"
		)
	fi
	echo "Wi-Fi: saved network '$ssid'"
	live || return 0
	rc-service -q iwd status 2>/dev/null || rc-service -q iwd start
	# iwd reads the new profile by itself but autoconnects only after its
	# next periodic scan, which can take minutes: ask for the network now
	n=0
	while [ "$n" -lt 30 ]; do
		if iwctl station "$WIFI_IF" show 2>/dev/null | grep -qE 'State[[:space:]]+connected'; then
			echo "Wi-Fi: connected: $(ip -4 addr show "$WIFI_IF" 2>/dev/null | awk '/inet / { print $2 }')"
			return 0
		fi
		[ $((n % 10)) -ne 0 ] || iwctl --dont-ask station "$WIFI_IF" connect "$ssid" >/dev/null 2>&1 || true
		sleep 1
		n=$((n + 1))
	done
	echo "Wi-Fi: not connected after 30 s; iwd keeps trying. Check with"
	echo "  iwctl station $WIFI_IF show; a wrong passphrase shows in logread | grep iwd"
}

# Drop what was typed during a wait (e.g. Enter pressed while Wi-Fi
# connects), so it does not answer the next questions
flush_input() {
	local s
	[ -t 0 ] || return 0
	s=$(stty -g 2>/dev/null) || return 0
	stty -icanon min 0 time 0 2>/dev/null
	cat > /dev/null 2>&1
	stty "$s" 2>/dev/null
}

# The country decides the allowed channels and transmit power; cfg80211
# reads it when the module loads, so it applies from the next boot.
set_country() {
	local cc
	cc=$(echo "$1" | tr '[:lower:]' '[:upper:]')
	echo "$cc" | grep -qE '^([A-Z]{2}|00)$' || die "Wi-Fi country: a two-letter country code (e.g. DE), or 00"
	mkdir -p "${REGDOM_CONF%/*}"
	printf '# flame-setup: Wi-Fi regulatory domain\noptions cfg80211 ieee80211_regdom=%s\n' "$cc" > "$REGDOM_CONF"
	! live || iw reg set "$cc" 2>/dev/null || true
	echo "Wi-Fi country: $cc (fully applied at the next boot)"
}

cur_country() {
	local c
	c=$(sed -n 's/.*ieee80211_regdom=\([A-Za-z0-9]*\).*/\1/p' "$REGDOM_CONF" 2>/dev/null)
	echo "${c:-not set}"
}

cur_wifi() {
	local f n out=""
	for f in "$IWD_DIR"/*.psk "$IWD_DIR"/*.open; do
		[ -f "$f" ] || continue
		n=${f##*/}
		out="$out ${n%.*}"
	done
	echo "${out# }"
}

# --- sudo, docker ------------------------------------------------------

set_nopasswd() {
	local other
	case "$1" in
	yes)
		(
			umask 337
			printf '%s ALL=(ALL:ALL) NOPASSWD: ALL\n' "$LOGIN" > "$NOPASSWD"
		)
		chmod 440 "$NOPASSWD"
		echo "sudo without password: yes"
		;;
	no)
		rm -f "$NOPASSWD"
		echo "sudo without password: no"
		other=$(grep -lE "^${LOGIN}[[:space:]].*NOPASSWD" "$R"/etc/sudoers.d/* 2>/dev/null)
		[ -z "$other" ] || echo "  note: still granted by $other"
		;;
	*) die "--sudo-nopasswd takes yes or no" ;;
	esac
}

cur_nopasswd() {
	if grep -qsE "^${LOGIN}[[:space:]].*NOPASSWD" "$R"/etc/sudoers.d/* 2>/dev/null; then
		echo yes
	else
		echo no
	fi
}

# in_group <group>: is the login user a listed member
in_group() {
	awk -F: -v g="$1" -v u="$LOGIN" '
		$1 == g { n = split($4, m, ","); for (i = 1; i <= n; i++) if (m[i] == u) f = 1 }
		END { exit !f }' "$R/etc/group"
}

# group_member <group> add|del
group_member() {
	local tmp
	tmp=$(mktemp)
	awk -F: -v OFS=: -v g="$1" -v u="$LOGIN" -v op="$2" '
		$1 == g {
			n = split($4, m, ","); out = ""
			for (i = 1; i <= n; i++)
				if (m[i] != "" && m[i] != u) out = out (out == "" ? "" : ",") m[i]
			if (op == "add") out = out (out == "" ? "" : ",") u
			$4 = out
		}
		{ print }' "$R/etc/group" > "$tmp" && cat "$tmp" > "$R/etc/group"
	rm -f "$tmp"
}

set_docker() {
	grep -q '^docker:' "$R/etc/group" || die "docker: no docker group (flame-docker not installed)"
	case "$1" in
	yes) group_member docker add ;;
	no) group_member docker del ;;
	*) die "--docker-group takes yes or no" ;;
	esac
	echo "docker without sudo: $1 (takes effect at the next login)"
}

cur_docker() {
	if ! grep -q '^docker:' "$R/etc/group"; then
		echo "n/a"
	elif in_group docker; then
		echo yes
	else
		echo no
	fi
}

# --- USB password login ------------------------------------------------

reload_sshd() {
	local sshd
	live || return 0
	sshd=$(command -v sshd.pam || command -v sshd) || return 0
	"$sshd" -t || die "sshd rejects its configuration; nothing reloaded"
	rc-service -q sshd reload
}

set_usb_password() {
	case "$1" in
	yes)
		install -m 644 "$USB_PW_TEMPLATE" "$USB_PW_CONF"
		;;
	no)
		if [ "$(key_count)" -eq 0 ] && [ "$force" = 0 ]; then
			die "no SSH key for $LOGIN yet: add one first (--ssh-key), or --force"
		fi
		rm -f "$USB_PW_CONF"
		;;
	*) die "--usb-password takes yes or no" ;;
	esac
	reload_sshd
	echo "password login over USB: $1"
}

cur_usb_password() {
	if [ -e "$USB_PW_CONF" ]; then echo yes; else echo no; fi
}

# --- status and the interactive run ------------------------------------

status() {
	local lastchg
	echo "login user:              $LOGIN"
	echo "SSH keys:                $(key_count)"
	lastchg=$(awk -F: -v u="$LOGIN" '$1 == u { print $3 }' "$R/etc/shadow" 2>/dev/null)
	[ "$lastchg" != 0 ] || echo "password:                initial one, must be changed at the next login"
	echo "hostname:                $(cur_hostname)"
	echo "time zone:               $(cur_timezone)"
	echo "Wi-Fi country:           $(cur_country)"
	echo "Wi-Fi networks:          $(cur_wifi)"
	echo "sudo without password:   $(cur_nopasswd)"
	echo "docker without sudo:     $(cur_docker)"
	echo "password login over USB: $(cur_usb_password)"
}

ask() { # <question> <default>: the answer, or the default on Enter
	local a
	printf '%s [%s]: ' "$1" "$2" >&2
	read -r a || a=""
	echo "${a:-$2}"
}

yesno() { # <answer> -> yes|no, or empty
	case "$1" in
	y | Y | yes | Yes | YES) echo yes ;;
	n | N | no | No | NO) echo no ;;
	esac
}

interactive() {
	local a cur pass
	status
	echo
	echo "Press Enter to keep a setting."
	printf 'SSH public key for %s (paste one line, Enter skips): ' "$LOGIN" >&2
	read -r a || a=""
	[ -z "$a" ] || set_key "$a"

	cur=$(cur_hostname)
	a=$(ask "Hostname" "$cur")
	[ "$a" = "$cur" ] || set_hostname "$a"

	cur=$(cur_timezone)
	a=$(ask "Time zone (Area/City)" "$cur")
	[ "$a" = "$cur" ] || set_timezone "$a"

	cur=$(cur_country)
	a=$(ask "Wi-Fi country, two letters (e.g. DE)" "$cur")
	[ "$a" = "$cur" ] || set_country "$a"

	printf 'Wi-Fi network name (Enter skips): ' >&2
	read -r a || a=""
	if [ -n "$a" ]; then
		printf 'Passphrase (not shown; empty for an open network): ' >&2
		stty -echo 2>/dev/null
		read -r pass || pass=""
		stty echo 2>/dev/null
		echo >&2
		set_wifi "$a" "$pass"
		flush_input
	fi

	cur=$(cur_nopasswd)
	a=$(yesno "$(ask "sudo without a password (yes/no)" "$cur")")
	[ -z "$a" ] || [ "$a" = "$cur" ] || set_nopasswd "$a"

	cur=$(cur_docker)
	if [ "$cur" != "n/a" ]; then
		a=$(yesno "$(ask "docker without sudo, root-equivalent (yes/no)" "$cur")")
		[ -z "$a" ] || [ "$a" = "$cur" ] || set_docker "$a"
	fi

	cur=$(cur_usb_password)
	if [ "$cur" = yes ] && [ "$(key_count)" -gt 0 ]; then
		echo "An SSH key is set up. Check in a second terminal that it logs you in"
		echo "(ssh $LOGIN@172.16.42.1), then turn the password login off."
		a=$(yesno "$(ask "Keep password login over USB (yes/no)" yes)")
		[ "$a" != no ] || set_usb_password no
	fi
	echo
	echo "Done. flame-setup --status shows the settings."
}

force=0
[ "$(id -u)" = 0 ] || [ -n "$R" ] || die "run as root: sudo flame-setup"
[ -n "$(pw_field 1)" ] || die "no user $LOGIN"

if [ $# -eq 0 ]; then
	interactive
	exit 0
fi
for a in "$@"; do
	[ "$a" != --force ] || force=1
done
while [ $# -gt 0 ]; do
	case "$1" in
	--status) status ;;
	--force) ;;
	--ssh-key) [ $# -ge 2 ] || die "$1 needs a value"; set_key "$2"; shift ;;
	--hostname) [ $# -ge 2 ] || die "$1 needs a value"; set_hostname "$2"; shift ;;
	--timezone) [ $# -ge 2 ] || die "$1 needs a value"; set_timezone "$2"; shift ;;
	--wifi-country) [ $# -ge 2 ] || die "$1 needs a value"; set_country "$2"; shift ;;
	--wifi)
		[ $# -ge 2 ] || die "$1 needs a value"
		if [ -n "${FLAME_WIFI_PASSPHRASE+set}" ]; then
			set_wifi "$2" "$FLAME_WIFI_PASSPHRASE"
		else
			printf 'Passphrase for %s (not shown; empty for an open network): ' "$2" >&2
			stty -echo 2>/dev/null
			read -r pass || pass=""
			stty echo 2>/dev/null
			echo >&2
			set_wifi "$2" "$pass"
		fi
		shift
		;;
	--sudo-nopasswd) [ $# -ge 2 ] || die "$1 needs a value"; set_nopasswd "$2"; shift ;;
	--docker-group) [ $# -ge 2 ] || die "$1 needs a value"; set_docker "$2"; shift ;;
	--usb-password) [ $# -ge 2 ] || die "$1 needs a value"; set_usb_password "$2"; shift ;;
	-h | --help) awk 'NR > 1 && /^# SPDX/ { next } NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;;
	*) die "unknown option $1 (flame-setup --help)" ;;
	esac
	shift
done
