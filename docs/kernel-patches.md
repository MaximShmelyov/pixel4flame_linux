# Kernel fork: linux-postmarketos-qcom-sm8150 for the google-flame server

Package: [`pmaports-overlay/device/testing/linux-postmarketos-qcom-sm8150`](../pmaports-overlay/device/testing/linux-postmarketos-qcom-sm8150).
Base: `soc/qualcomm-sm8150/linux` tag `v7.0.0-sm8150` (`8e126dbc4044`), the
same source as pmaports `linux-postmarketos-qcom-sm8150` 7.0.0-r3. The fork
uses `pkgrel=100+` so local builds always take precedence over the binary repo.

| File | What it does |
|---|---|
| `1001-qcom_smbx-fix-SMB5-register-scaling.patch` | Per-generation FV/FCC/ICL scaling for PM8150B/PM7250B (3.6 V + n·10 mV, 50 mA steps). FV comes from `constant-charge-voltage-max-microvolt`, FCC from `constant-charge-current-max-microamp`. Charging stays off until both are programmed. Also fixes the battery-OV status read and the watchdog pet address |
| `1002-qcom_smbx-expose-charge-control-properties.patch` | sysfs: `constant_charge_current` (rw, only below the DT limit), `constant_charge_current_max`, `constant_charge_voltage` (FV readback), `charge_behaviour` (`auto` / `inhibit-charge` / `force-discharge`) |
| `1003-google-flame-always-on-charging-profile.patch` | Battery node: CV 4.15 V, FCC 1.0 A (stock limits: 4.40 V, 2.8 A) |
| `1004-qcom_smbx-decode-SMB5-charger-status.patch` | PM8150B encodes `BATTERY_CHARGER_STATUS_1` differently from PMI8998 (0 inhibit, 1 trickle, 2 pre, 3 full-on, 4 taper, 5 terminate, 6 pause, 7 disable; vendor `smb5-reg.h`); translate it, so `status` reads right. The battery over-voltage message becomes `dev_dbg` (it fires on every poll while the battery sits above FV) |
| `1005-arm64-dts-qcom-sm8150-google-flame-enable-the-PMIC-w.patch` | (r104) `qcom,pm8916-wdt` node under `&pon`: the PM8150 gen2 PON has the PMIC watchdog at the PM8916 offsets (0x854–0x858); `pm8916_wdt` gives `/dev/watchdog1` ([u-boot.md](u-boot.md#watchdogs)) |
| `1006-arm64-dts-qcom-sm8150-google-flame-make-the-Type-C-p.patch` | (r105) Type-C connector: drop `sink-vdos` (tcpm requires `sink-vdos-v1` with it, `tcpm_fw_get_snk_vdos()`, so `qcom,pmic-typec` failed with −22) and sink 5 V only (9 V input not checked with this charger setup) |
| `1007-arm64-dts-qcom-sm8150-google-flame-enable-USB-3-QMP-.patch` | (r114) USB 3: QMP combo PHY on (`l3c`/`l5a`, `orientation-switch`), connector `port@1` ↔ PHY, dwc3 with the USB3 PHY and `maximum-speed = "super-speed"`, `dispcc` without the PHY's DP clock parents (DisplayPort is not used). Text corrected 2026-11-25, DTB unchanged: six r119 boots with the parents came up, so they are not a hang by themselves; r107 hung once with them, cause unknown |
| `1008-usb-dwc3-core-skip-LLUCTL-outside-the-mapped-registe.patch` | (r114; text corrected in r119) `dwc3_core_init()` skips `LLUCTL` (0xd024) when it lies past the mapped register window (0xcd00 in `sm8150.dtsi`). r117 writes the register fine with a larger window, so the r109–r113 hang was more likely the unmapped access (not seen directly). A guard only since `1010` |
| `1009-usb-typec-qcom-pmic-typec-really-open-CC-on-a-port-r.patch` | (r116) `set_cc(TYPEC_CC_OPEN)` writes `TYPEC_DISABLE_CMD`: the 80 µA Rp it selected before kept the partner attached, so a tcpm `PORT_RESET` (registration, `ERROR_RECOVERY`, `port_type` writes) never looked like a detach. Now the PD hub drops VBUS and negotiates again. It does not fix SuperSpeed at boot; a runtime `port_type` sink → dual helped once (2026-11-22) and 0 of 5 times (2026-11-23) |
| `1010-arm64-dts-qcom-sm8150-google-flame-map-LLUCTL-so-dwc.patch` | (r117) dwc3 window 0xd100, so `LLUCTL` is mapped and dwc3 forces Gen 1 for `maximum-speed = "super-speed"`, as every stock Google overlay sets (`dwc3@a600000` in the factory DTBOs; the SoC base says `super-speed-plus`). Without it the link ran at Gen 2 (r114–r116) |
| `1011-usb-dwc3-take-the-gadget-pull-up-off-while-no-partne.patch` | (r119) With the Type-C role switch at "none" dwc3 stays in device mode, but the UDC core is told VBUS is absent (`usb_udc_vbus_handler()`), which takes the bound gadget's D+ pull-up off. Before, it back-powered a hotplugged USB-C SSD (1.44 V on VBUS, above vSafe0V), so the port never became a source |
| `server.config` | Kconfig fragment merged in `prepare()`: Docker/nftables gaps (incl. `NF_CT_NETLINK` for dockerd's conntrack cleanup, since r103), zram backends, built-in `qcom-wdt`, lockup/hung-task detectors, `PANIC_TIMEOUT=10`, `RT_GROUP_SCHED` off, `USB_UAS` (r115). `prepare()` fails the build if kconfig drops any line |
| `LOCALVERSION` | Since r103 `prepare()` sets `CONFIG_LOCALVERSION="-sm8150-r$pkgrel"` (with `sed`: `scripts/config` needs bash, which the build chroot lacks), so each package release has its own `/lib/modules/<release>` and a fallback kernel kept by flame-boot never loads another build's modules |

Expected PM8150B registers (SID 2): `0x1070 = 0x37` (FV 4.15 V),
`0x1061 = 0x14` (FCC 1.0 A), `0x1370 = 0x1e` on a DCP (ICL 1.5 A).
The unpatched driver writes `0x1070 = 0x7a` (4.82 V) and `0x1061 = 0x4e` (3.9 A).

## Building

`ci/build-kernel.sh` runs the same steps locally and in CI:
1. Fetches pmaports at the pin in `pmaports-overlay/pmaports.pin` (channel v26.06) and copies the overlay on top.
2. Builds the package with pmbootstrap 3.12.1 (cross-native, aarch64).
3. Runs `ci/verify-kernel.sh`, which checks:
   - the flame DTB contains the charging profile;
   - every `server.config` line made it into the final config;
   - `pmbootstrap kconfig check` passes for `containers,nftables,zram`.

Results go to `out/`: the apk, the final `config`, the flame DTB/DTS and the
kconfig check log.

Local and CI builds are described in [building.md](building.md); the same
commit gives the same bytes.

## Changing the patches

The patches `1001` and up are `git format-patch` output of a branch on top
of `v7.0.0-sm8150`. To change them:
1. Clone `https://gitlab.postmarketos.org/soc/qualcomm-sm8150/linux`, check out
   `v7.0.0-sm8150` and apply the patches with `git am` (the `0*.patch`
   files are applied by the APKBUILD and are not part of the series).
2. Edit and commit.
3. Re-export with `git format-patch --no-signature --start-number 1001 v7.0.0-sm8150..HEAD`.
4. Copy the patches into the package directory.
5. Update `sha512sums` in the APKBUILD and bump `pkgrel`.

The patches `0001`-`0003` come with the pmaports package the fork is based on
(main `5832e3453`, 7.0.0-r3):
UFS for flame, a libbpf fix and the USB role fix for xiaomi-vayu.

## On-device verification (first boot with this kernel)

```sh
P=/sys/class/power_supply/pm8150b-charger
dmesg | grep -iE 'smbx|Float voltage|Fast charge current'
cat $P/constant_charge_voltage     # expect 4150000
cat $P/constant_charge_current     # expect 1000000
cat $P/charge_behaviour            # expect [auto] inhibit-charge force-discharge
# Battery side: voltage must plateau at <= ~4.16 V while plugged in
B=/sys/class/power_supply/max1720x
watch -n5 "cat $B/voltage_now $B/current_now $B/temp $B/capacity"
# Inhibit test: USB keeps powering the system, battery current goes to ~0
echo inhibit-charge > $P/charge_behaviour; sleep 30; cat $B/current_now
echo auto > $P/charge_behaviour
zcat /proc/config.gz | grep -E 'QCOM_WDT|IP_NF_RAW|RT_GROUP_SCHED|PANIC_TIMEOUT'
```
