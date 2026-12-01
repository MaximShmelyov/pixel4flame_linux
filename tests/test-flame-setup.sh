#!/bin/sh
# SPDX-License-Identifier: MIT
# Tests for flame-setup against a fake root (FLAME_ROOT).
# Usage: test-flame-setup.sh   (root: the key directory is chowned; any POSIX sh)
set -u
root="$(cd "$(dirname "$0")/.." && pwd)"
src="$root/pmaports-overlay/main/flame-server-config"
T=$(mktemp -d)
fail=0
trap 'rm -rf "$T"' EXIT

check() { # <name> <want> <got>
	if [ "$2" = "$3" ]; then
		echo "ok   $1"
	else
		echo "FAIL $1: want '$2' got '$3'"
		fail=1
	fi
}

F="$T/root"
mkdir -p "$F/etc/ssh/sshd_config.d" "$F/etc/sudoers.d" "$F/home/user" \
	"$F/usr/share/flame-server-config" "$F/usr/share/zoneinfo/Europe" "$T/bin"
cat > "$F/etc/passwd" <<'EOF'
root:x:0:0:root:/root:/bin/sh
user:x:10000:10000::/home/user:/bin/sh
EOF
cat > "$F/etc/group" <<'EOF'
wheel:x:10:root,user
docker:x:105:other
user:x:10000:
EOF
printf 'root:!:20000:0:::::\nuser:$6$x$y:0:0:99999:7:::\n' > "$F/etc/shadow"
printf 'google-flame\n' > "$F/etc/hostname"
printf '127.0.0.1\tgoogle-flame localhost.localdomain localhost\n::1\t\tlocalhost\n' > "$F/etc/hosts"
: > "$F/usr/share/zoneinfo/Europe/Berlin"
: > "$F/usr/share/zoneinfo/UTC"
cp "$src/sshd-usb-password.conf" "$F/usr/share/flame-server-config/"
cp "$src/sshd-usb-password.conf" "$F/etc/ssh/sshd_config.d/90-flame-usb-password.conf"
# ssh-keygen -l -f FILE: accept what looks like an ed25519 public key
cat > "$T/bin/ssh-keygen" <<'EOF'
#!/bin/sh
grep -q '^ssh-ed25519 AAAA' "$3"
EOF
chmod 755 "$T/bin/ssh-keygen"

export FLAME_ROOT="$F" PATH="$T/bin:$PATH" LC_ALL=C
setup() { sh "$src/flame-setup.sh" "$@"; }
key="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAItest test@host"
akeys="$F/home/user/.ssh/authorized_keys"

setup --usb-password no >/dev/null 2>&1
check "usb password off refused without a key" "1 yes" "$? $([ -e "$F/etc/ssh/sshd_config.d/90-flame-usb-password.conf" ] && echo yes)"

setup --ssh-key "not a key" >/dev/null 2>&1
check "invalid key refused" "1 no" "$? $([ -e "$akeys" ] && echo yes || echo no)"

setup --ssh-key "$key" >/dev/null
check "key added" "0 $key" "$? $(cat "$akeys")"
setup --ssh-key "$key" >/dev/null
check "same key not added twice" "1" "$(wc -l < "$akeys" | tr -d ' ')"
printf '%s\n' "$key" | sed 's/test@host/file@host/' > "$T/key.pub"
setup --ssh-key "$T/key.pub" >/dev/null
check "key from a file" "2" "$(wc -l < "$akeys" | tr -d ' ')"
check "key dir mode and owner" "700 600 10000" \
	"$(stat -c %a "$F/home/user/.ssh") $(stat -c %a "$akeys") $(stat -c %u "$akeys")"

setup --hostname Bad_Name >/dev/null 2>&1
check "invalid hostname refused" "1 google-flame" "$? $(cat "$F/etc/hostname")"
setup --hostname myflame >/dev/null
check "hostname set" "myflame" "$(cat "$F/etc/hostname")"
check "hosts line" "$(printf '127.0.0.1\tmyflame localhost.localdomain localhost')" "$(head -n 1 "$F/etc/hosts")"
check "hosts keeps ::1" "2" "$(wc -l < "$F/etc/hosts" | tr -d ' ')"

setup --timezone Mars/Base >/dev/null 2>&1
check "unknown zone refused" "1" "$?"
setup --timezone ../../etc/passwd >/dev/null 2>&1
check "zone path refused" "1" "$?"
setup --timezone Europe/Berlin >/dev/null
check "zone set" "/usr/share/zoneinfo/Europe/Berlin" "$(readlink "$F/etc/localtime")"

FLAME_WIFI_PASSPHRASE=short setup --wifi Home >/dev/null 2>&1
check "short passphrase refused" "1" "$?"
FLAME_WIFI_PASSPHRASE='secret pass 1' setup --wifi "Home Net" >/dev/null
check "plain ssid file" "$(printf '[Security]\nPassphrase=secret pass 1')" "$(cat "$F/var/lib/iwd/Home Net.psk")"
check "profile mode" "600" "$(stat -c %a "$F/var/lib/iwd/Home Net.psk")"
FLAME_WIFI_PASSPHRASE='12345678' setup --wifi "Café" >/dev/null
check "hex ssid file" "yes" "$([ -f "$F/var/lib/iwd/=436166c3a9.psk" ] && echo yes)"
FLAME_WIFI_PASSPHRASE='' setup --wifi "Guest" >/dev/null
check "open network" "yes" "$([ -f "$F/var/lib/iwd/Guest.open" ] && echo yes)"

setup --wifi-country DEU >/dev/null 2>&1
check "invalid country refused" "1 no" "$? $([ -e "$F/etc/modprobe.d/flame-wifi-country.conf" ] && echo yes || echo no)"
setup --wifi-country de >/dev/null
check "country set, upper case" "options cfg80211 ieee80211_regdom=DE" "$(grep -v '^#' "$F/etc/modprobe.d/flame-wifi-country.conf")"
check "status shows the country" "DE" "$(setup --status | sed -n 's/^Wi-Fi country: *//p')"

setup --sudo-nopasswd yes >/dev/null
check "nopasswd on" "user ALL=(ALL:ALL) NOPASSWD: ALL 440" \
	"$(cat "$F/etc/sudoers.d/90-flame-nopasswd") $(stat -c %a "$F/etc/sudoers.d/90-flame-nopasswd")"
setup --sudo-nopasswd no >/dev/null
check "nopasswd off" "no" "$([ -e "$F/etc/sudoers.d/90-flame-nopasswd" ] && echo yes || echo no)"

setup --docker-group yes >/dev/null
check "docker group add" "docker:x:105:other,user" "$(grep '^docker:' "$F/etc/group")"
setup --docker-group yes >/dev/null
check "docker group add twice" "docker:x:105:other,user" "$(grep '^docker:' "$F/etc/group")"
setup --docker-group no >/dev/null
check "docker group del" "docker:x:105:other" "$(grep '^docker:' "$F/etc/group")"
check "other groups untouched" "wheel:x:10:root,user" "$(grep '^wheel:' "$F/etc/group")"

setup --usb-password no >/dev/null
check "usb password off with a key" "no" "$([ -e "$F/etc/ssh/sshd_config.d/90-flame-usb-password.conf" ] && echo yes || echo no)"
setup --usb-password yes >/dev/null
check "usb password back on" "yes" "$([ -e "$F/etc/ssh/sshd_config.d/90-flame-usb-password.conf" ] && echo yes)"

out=$(setup --status)
check "status" "2 myflame Europe/Berlin yes initial" \
	"$(echo "$out" | awk '/^SSH keys/ { k = $3 } /^hostname/ { h = $2 } /^time zone/ { z = $3 }
		/^password login/ { u = $5 } /^password:/ { p = $2 } END { print k, h, z, u, p }')"
check "status lists networks" "=436166c3a9 Guest Home Net" \
	"$(echo "$out" | sed -n 's/^Wi-Fi networks: *//p' | tr ' ' '\n' | sort | tr '\n' ' ' | sed 's/ $//')"

# Interactive: Enter keeps everything, one answer changes the hostname
printf '\nother\n\n\n\n\n\n\n' | setup >/dev/null 2>&1
check "interactive changes only the answer" "other Europe/Berlin DE" \
	"$(cat "$F/etc/hostname") $(readlink "$F/etc/localtime" | sed 's|.*/zoneinfo/||') $(sed -n 's/.*regdom=//p' "$F/etc/modprobe.d/flame-wifi-country.conf")"

check "help starts with the summary" "flame-setup: first-boot setup" "$(setup --help | head -n 1 | cut -c1-29)"

setup --bogus >/dev/null 2>&1
check "unknown option" "1" "$?"

exit "$fail"
