#!/bin/sh
# SPDX-License-Identifier: MIT
# Unpack the built kernel apk and assert the server-specific results:
# charging profile in the flame DTB and kconfig categories on the final config.
# Usage: ci/verify-kernel.sh <apk> <out-dir>
# Needs: dtc, and ci/pmb.sh env (PMB_DIR, PMAPORTS_DIR, PMB_WORK) for kconfig check.
set -e  # also when invoked as 'sh script', where the shebang flag is ignored

apk="${1:?usage: $0 <apk> <out-dir>}"
out="${2:?usage: $0 <apk> <out-dir>}"
flavor=postmarketos-qcom-sm8150
root="$(cd "$(dirname "$0")/.." && pwd)"

# Only what this script writes: OUT_DIR may hold other artifacts
rm -rf "$out/pkg"
mkdir -p "$out/pkg"
# An apk is several concatenated gzip'd tar streams
tar -xzif "$apk" -C "$out/pkg" 2>/dev/null || true

dtb="$out/pkg/boot/dtbs/qcom/sm8150-google-flame.dtb"
cfg="$out/pkg/usr/share/kernel/$flavor/config"
[ -f "$dtb" ] || { echo "missing $dtb"; exit 1; }
[ -f "$cfg" ] || { echo "missing $cfg"; exit 1; }

cp "$dtb" "$cfg" "$out/"
dtc -q -I dtb -O dts -o "$out/sm8150-google-flame.dts" "$dtb"

fail=0
check_dts() {
	if grep -q "$1" "$out/sm8150-google-flame.dts"; then
		echo "OK   dtb: $1"
	else
		echo "FAIL dtb: $1"
		fail=1
	fi
}
# 4150000 uV and 1000000 uA
check_dts 'constant-charge-voltage-max-microvolt = <0x3f52f0>;'
check_dts 'constant-charge-current-max-microamp = <0xf4240>;'
check_dts 'voltage-max-design-microvolt = <0x432380>;'

# Every line of server.config must be in the final config
while IFS= read -r opt; do
	case "$opt" in
	CONFIG_*|"# CONFIG_"*" is not set") ;;
	*) continue ;;
	esac
	if grep -qxF "$opt" "$cfg"; then
		echo "OK   kconfig: $opt"
	else
		echo "FAIL kconfig: $opt"
		fail=1
	fi
done < "$root/pmaports-overlay/device/testing/linux-$flavor/server.config"

"$root/ci/pmb.sh" kconfig check --file "$cfg" --categories containers,nftables,zram \
	> "$out/kconfig-check.txt" 2>&1 || fail=1
cat "$out/kconfig-check.txt"

exit "$fail"
