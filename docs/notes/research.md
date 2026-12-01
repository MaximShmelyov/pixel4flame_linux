# Phase 1: research (2026-11-19)

Can a Pixel 4 (`google-flame`) run as a headless 24/7 server on mainline
Linux? This is the state of the sources on **2026-11-19**, before
anything was flashed. Findings that later tests changed are marked.

| Source | Revision |
|---|---|
| pmaports `main` | `5832e3453` (2026-11-19) |
| pmaports `v26.06` | head of 2026-11-19 |
| Kernel `soc/qualcomm-sm8150/linux`, tag `v7.0.0-sm8150` | `8e126dbc4044` (mainline `v7.0` `028ef9c96e96` plus 97 SM8150 patches) |
| Kernel branch `sm8150/7.4-rc1-wip` | `86acb688ed7d` (2026-11-12) |
| pmbootstrap | 3.12.1, `e0dfe2c` |
| U-Boot `gitlab.com/andrewgigena/u-boot`, branch `andrew/google-flame` | `0c42ac32` (2025-07-31) |
| Wiki page `Google_Pixel_4_(google-flame)` | oldid 109631 (2026-10-14) |
| Google's downstream kernel, `android.googlesource.com/kernel/msm`, branch `android-msm-coral-4.14-android13` | `qpnp-smb5.c` |

## What changed against common knowledge

| Assumed | Found | Evidence |
|---|---|---|
| postmarketOS | The project is also branded Nura: `gitlab.postmarketos.org` redirects to `gitlab.nura.eco`, the wiki moved to `wiki.nura.eco` | redirects; pmaports commits; the wiki rename of 2026-09-27/28 |
| Kernel from `gitlab.com/sm8150-mainline` | In `main`: `linux-postmarketos-qcom-sm8150` 7.0.0-r3 from `soc/qualcomm-sm8150/linux`, tag `v7.0.0-sm8150` | APKBUILD; update to 7.0 in `87114f6b2` (merged 2026-10-13) |
| Only in edge | The flame packages are also in stable `v26.06` (Alpine 3.24), with kernel 6.17.0 from the old repository | `origin/v26.06:device/testing/` |
| Boot: ABL → U-Boot → kernel | ABL → U-Boot (boot partition) → **systemd-boot** → `linux.efi` (EFI_ZBOOT) | `device-google-flame` depends on `systemd-boot`; `CONFIG_EFI_ZBOOT=y` |
| Modem "partly working" | Wiki: calls, SMS, mobile data, GPS, camera and **USB OTG** broken | wiki status fields |
| The SMB5 charger patch is not merged | Not in mainline (`v7.4-rc1` has no SMB5 in `qcom_smbx.c`), but **in the SM8150 kernel** with Casey Connolly's series | `23cfe4639649 power: supply: qcom_smbx: add smb5 support` |
| Fuel gauge unknown | Two: **MAX17201** (`max1720x`) and the PMIC fuel gauge (`qcom_fg`, downstream) | DTS: `&i2c7 fuel-gauge@36`, `&pm8150b_fg` |

Since February 2026 the wiki status did not change. The flame DTS was
last changed on 2025-08-08 (`e8b4605922e5`), and the U-Boot branch on
2025-07-31. In pmaports: an LLVM build (2026-02-19), the
`hexagonfs-firmware-loader` dependency dropped (`0b99b960d`), firmware
moved to `/usr/lib` (`287483c4e`), the kernel moved to 7.0.0
(2026-10-13). The port works but is barely developed.

## The critical finding: PM8150B charging registers in the wrong scale

`qcom_smbx.c` in `v7.0.0-sm8150` programs SMB5 (PM8150B) with the SMB2
(PMI8998) encoding:

```c
// qcom_smbx.c (v7.0.0-sm8150), smb_probe()
rc = (chip->batt_info->voltage_max_design_uv - 3487500) / 7500 + 1;   // FLOAT_VOLTAGE_CFG (base+0x70)
regmap_write(..., chip->base + FAST_CHARGE_CURRENT_CFG, 1950000 / CURRENT_SCALE_FACTOR); // 25000
```

Google's downstream driver for the Pixel 4 (`qpnp-smb5.c`, lines
116–137, `smb5_pm8150b_params`) uses other parameters for this PMIC:

| Register | Downstream PM8150B | Upstream writes | Result on PM8150B |
|---|---|---|---|
| FV `0x1070` | 3.600 V + n × **10 mV** (max 4.79 V) | n = (4.4 − 3.4875) / 0.0075 + 1 = **122** | 3.6 + 1.22 = **4.82 V**, above the hardware maximum |
| FCC `0x1061` | n × **50 mA** | 1 950 000 / 25 000 = **78** | **3.9 A** for a 2800 mAh cell (≈ 1.4 C) |
| ICL `0x1370` | n × **50 mA** | value / 25 000 | **twice** the request |

The register addresses match (`smb5-reg.h`: `CHGR_BASE 0x1000`, `+0x70`,
`+0x61`, `USBIN_BASE 0x1300`, `+0x70`), so the writes land in exactly
these registers. In addition:
- the upstream smbx fixes of 2026-08 (`2a26d260e72a`, `a2d7dc538da2`,
  `2f0dec120078`, `1fba78714201`) are in mainline 7.3/7.4 but not in
  `v7.0.0-sm8150`, which is plain 7.0 without stable updates;
- mainline has no charge temperature control of its own; only the PMIC's
  hardware JEITA remains;
- "Battery: works" on the wiki means it charges and reports a level;
  nobody had checked the charge voltage.

Conclusion: on a three-year-old 4.4 V cell this overcharges towards the
pack protection threshold. Until the fix is on the device, the phone must
not charge unattended with this kernel. The fix is a ~40-line patch with
per-generation scale parameters, and it also gives a hardware charge
limit through the device tree. That means building our own kernel.

**Later:** patches `1001`–`1004`; on 2026-11-20 the registers read
`0x1070 = 0x37` (4.15 V) and `0x1061 = 0x14` (1.0 A) on the device.

## Feature table

From the wiki (oldid 109631); the last column is what `v7.0.0-sm8150`
shows.

| Feature | Wiki | DTS and config |
|---|---|---|
| Flashing, USB networking, UFS | works | `&ufs_mem_hc` okay |
| Battery | works | charger and two fuel gauges |
| Screen, touch, 3D | works | `DRM_MSM=y`, panel NT37280 built in, Adreno 640 with zap shader |
| UART | yes (pinout not described) | `uart2` = `serial0`, `stdout-path` 115200 |
| Wi-Fi, Bluetooth | works | WCN3990, `ath10k_snoc=m`, `hci_qca` |
| Audio, camera, GPS, NFC, modem, sensors, haptics | broken | SLPI disabled, venus commented out |
| **USB OTG** | **broken** | `dr_mode otg` and role switch described; QMP PHY disabled ("When enabled the kernel crash") |
| FDE | broken | |
| U-Boot | works; USB host partial | |

## Charging and power supply

- Kernel patches in `v7.0.0-sm8150`:
  - `qcom_smbx`: disabling charging, the termination current, the maximum
    current, **SMB5 support**, AICL rerun, the pm8150b/pm7250b bindings;
  - `qcom_fg`: the driver with initial PM8150B support;
  - DTS: the `pm8150b_charger` node and the flame charger node
    (`9d07c11edcef`).
- The flame DTS enables `pm8150b_charger`, `pm8150b_fg`, `pm8150b_typec`,
  `pm8150b_vbus` and `max17201@36`. The battery node: 2800 mAh,
  3.85–4.40 V. It has no `constant-charge-current-max-microamp`.
- In `/sys/class/power_supply`, only `pm8150b-charger/status` (`0`
  suspends the USB input) and `current_max` (the input limit, with the
  same ×2 bug) are writable. **There is no `charge_behaviour`,
  `charge_control_end_threshold` or `charge_control_limit`.**
- Charge limit options, most reliable first:
  1. the fixed driver plus a lower voltage limit in the DTS: a hardware
     constant-voltage limit of about 70–80 %, no cycling;
  2. `charge_behaviour` in the driver (`inhibit-charge`), so the system
     runs from USB while the battery rests, and a daemon with hysteresis;
  3. without a kernel patch: only suspending the USB input with
     hysteresis. That gives shallow cycles and does not prevent 4.8 V
     while charging is on.

**Later:** options 1 and 2 were done (`1001`–`1003`).

## USB

- DTS: `&usb_1_dwc3 dr_mode = "otg"`, `usb-role-switch`; connector dual
  role, self-powered; source 5 V / 0.9 A, sink 5 V / 3 A and 9 V / 2.2 A.
  **USB 2.0 only** (`maximum-speed = "high-speed"`, QMP PHY commented
  out).
- Config: `TYPEC_QCOM_PMIC`, `TYPEC_TCPM`, `USB_ROLE_SWITCH`,
  `USB_DWC3_DUAL_ROLE`, `USB_XHCI_HCD` built in. `USB_RTL8152`,
  `USB_NET_AX88179_178A`, `USB_NET_CDCETHER` and `USB_NET_CDC_NCM` are
  modules.
- The wiki says OTG is broken. The related `xiaomi-vayu` (same PM8150B)
  fixed OTG in its DTS by dropping `try-power-role`; flame has no
  `try-power-role`.
- Charging and USB host at the same time (a PD hub) needs a data role
  swap: sink plus host. There was no public report of that working on
  SM8150.
- Fallback without host mode: the phone stays a USB device (NCM) attached
  to a router or mini PC, one cable for power and network.

**Later:** the Type-C driver failed to probe (`-22`); patch `1006` fixed
it, and USB host with a PD hub worked on 2026-11-22. USB 3 came with
patches `1007`–`1010`.

## kconfig check

Checked with the rules in pmaports' `kconfigcheck.toml`
(`pmb.parse.kconfig.check_file()`; pmbootstrap 3.12 uses `--categories
containers` instead of `--containers`).

| Category | Result | Missing |
|---|---|---|
| default | pass | |
| containers | **fail** | `IP_NF_RAW`, `IP6_NF_RAW`, `NF_TABLES_NETDEV`, `NFT_FIB_INET`, `NFT_FIB_NETDEV` |
| nftables | pass | |
| zram | fail | the LZ4, LZ4HC, LZO, 842 and DEFLATE backends; zstd is there and the default, so zram works |
| community_various | fail | `RT_GROUP_SCHED=y` (must be off), `UCLAMP_TASK*`, `DM_INTEGRITY` |
| usb, filesystems, iwd, netboot, uefi | fail | not relevant for the server |

Checked by hand against Docker's list:
- namespaces, cgroups (memory, pids, cpuset, blkio, CFS bandwidth, BPF),
  overlay, veth, bridge, macvlan, ipvlan, vxlan and seccomp are there;
- missing are only the raw tables (Docker 28+ writes rules there) and
  xfrm/esp (encrypted swarm overlays only);
- `RT_GROUP_SCHED=y` blocks the cgroup v2 `cpu` controller when a child
  group holds RT tasks, which breaks `--cpus`;
- `PANIC_TIMEOUT=0`: after a panic the kernel hangs forever;
- `QCOM_WDT=m`; no soft lockup detector.

**Later:** `server.config` fixes all of these.

## Wi-Fi

- `ATH10K_SNOC=m`. Firmware: `firmware-5.bin`, `board-2.bin`,
  `bdwlan-flame.bin`, and `wlanmdsp.mbn`, which runs in the modem's
  protection domain.
- Daemons come in through dependencies: `rmtfs` (device package →
  `soc-qcom-modem` → `msm-modem` → `msm-modem-uim-selection` → `rmtfs`),
  `tqftpserv` (`soc-qcom`). The PD mapper is in the kernel
  (`QCOM_PD_MAPPER=m`).
- Known issues:
  1. upstream 6.17 shuts ath10k down when the hardware is unreliable; the
     SM8150 team reverted that (`c22201bb8db6`). The `v26.06` kernel
     (6.17.0) lacks the revert. 7.0 has the upstream rework
     `f35a07a4842a` and no revert. Behaviour after a firmware crash: not
     tested;
  2. pmaports issue #3134: on the Pixel 3a (also WCN3990) the regulatory
     domain is stuck at US;
  3. pmaports issue #4554: on raphael tqftpserv refused the `wlanmdsp`
     path.
- Nothing was known about 24/7 stability.

## Thermal

- `QCOM_TSENS=y`. CPU zones: passive trips at 90/95 °C with cpufreq
  cooling, critical at 110 °C.
- **LMh** (`QCOM_LMH=y`, armed at 60 °C, threshold 85 °C) throttles in
  hardware through `cpufreq_hw`. That is the main protection; Android's
  thermal engine is not needed.
- The PMIC thermistors in the flame DTS (xo, skin, charger, USB-C, ...)
  only monitor (passive 125 °C without cooling maps), except `sdm-therm`:
  critical at 63 °C, shutdown.
- Missing: charge current reduction by battery temperature, apart from
  JEITA. That is the main thermal risk, together with the 3.9 A above. It
  takes a userspace daemon reading `max1720x/temp` (later:
  `flame-chargectl`).

## Factory image

- The wiki recommends updating to the last release first.
- At runtime `msm-firmware-loader` mounts the stock `modem_X`,
  `bluetooth_X`, `dsp_X` and `vendor_X` partitions read-only from `super`
  and takes missing firmware from there.
- The firmware in `firmware-google-flame` is signed by Google (ADSP
  `ADSP.HT.5.0.1-00201.1`, built 2022-05-27). TrustZone from `tz_X`
  authenticates it.
- So the stock firmware has to be intact and consistent: the last
  Android 13 build.
- The final build is **13.0.0 TP1A.221005.002.B2 (February 2023)**. The
  ADSP firmware of `firmware-google-flame` matches it down to the build
  number.

## Recovery

- U-Boot goes into `boot_a`/`boot_b` (64 MB). `abl_X` and `xbl_X` are not
  touched; the stock fastboot (Power + Volume Down) stays.
- U-Boot's menu also opens with Volume Down, but after the Google logo;
  pressed earlier, it leads into the stock fastboot.
- `super` is only mounted read-only; the root file system lives in
  `userdata`.
- Full rollback: `flash-all` of the factory image (with `-w`).
- **Lock the bootloader only on stock firmware that boots.** OEM
  unlocking can only be switched from Android.

## Display

- `DRM_MSM` and the panel driver are built in, so they cannot be
  blacklisted. `simplefb` uses the bootloader's buffer at `0x9C400000`
  (36 MB); `FRAMEBUFFER_CONSOLE=y`.
- Power the panel down through DRM DPMS (fbdev blank → panel unprepare →
  regulators off) rather than disabling the display in the DTS. Disabled,
  the panel stays as the bootloader left it: lit, with nothing to switch
  it off. It would save 36 MB at most.
- Emergency access:
  - UART on the USB-C SBU pins (`fastboot oem uart enable`, 115200;
    documented for the Pixel 3, not checked on flame);
  - the initramfs debug shell over USB;
  - pstore/ramoops (`PSTORE_RAM=y`, 4 MB at `0xa47ff000`).

**Later:** blanking through fbdev worked (`flame-headless`). ramoops stays
empty after every reboot.

## Remote processors and memory

- `adsp`, `cdsp` and `mpss` are enabled; `slpi` is disabled, `venus`
  commented out.
- MPSS, rmtfs and tqftpserv are required for Wi-Fi: the WCN3990 firmware
  runs in the modem's protection domain.
- CDSP and ADSP could be switched off: there is no userspace for them in
  mainline, and charging goes over SPMI here, not through the ADSP.
- Keep the GPU: Turnip/Vulkan on the Adreno 640 is the only usable
  accelerator.
- `no-map` carve-outs stay reserved until they are deleted from the DT.

Reserved memory in the flame DT, 465.6 MiB in all: mpss 180,
pil_faceauth 64, tz 63, framebuffer 36, adsp 30, slpi 24, cdsp 20,
qseecom 20, the rest about 29. Plus CMA (32 MB). Estimated `MemTotal`:
5.4–5.5 GiB; measured later: 5399 MiB.

## Stock image TP1A.221005.002.B2

| Component | Stock | `firmware-google-flame` |
|---|---|---|
| bootloader | `c2f2-0.5-8906123` | |
| radio, MPSS | `g8150-00123-220708-B-8810441`, `MPSS.HE.1.0.c12-00123` | not compared |
| ADSP | `ADSP.HT.5.0.1-00201.1`, build 8651371, 2022-05-27 | **the same** |
| CDSP | `CDSP.HT.2.0.1-00179`, 2022-03-24 | not compared |
| Wi-Fi board file | `/vendor/firmware/bdwlan-flame.bin` (26 328 bytes) | `bdwlan-flame.bin` |

The stock DTB (`dtbo.img` entry 11, "Google Inc. MSM sm8150 Flame") has
`qcom,board-id = <0x61E05 0>`, the same as the mainline DTS.

Google's charge parameters (`google,charger` / `google,battery` in that
overlay):

| Parameter | Value | |
|---|---|---|
| `google,fv-max-uv` | 4 400 000 | confirms that 4.82 V is out of range |
| `google,fcc-max-ua` | 2 800 000 | upstream writes 3.9 A |
| `google,chg-cv-limits` | 4.20 / 4.30 / 4.40 V | voltage steps |
| `google,chg-temp-limits` | 0 / 10 / 20 / 42 / 46 / 48 / 55 °C | temperature zones |
| `google,chg-cc-limits` (% of C) | 0–10 °C: 30/10/0 · 10–20: 50/30/30 · 20–42: 100/70/50 · 42–46: 80/50/50 · 46–48: 50/50/0 · 48–55: 30/0/0 | rows: zones, columns: voltage steps; no charging below 0 or above 55 °C |
| Battery Defender | after 6 h above 35 °C, holds about 80 % (4.27 V, recharge at 4.25 V / 79 %) | Google itself keeps a long-plugged phone at ≤ 80 % |
| `qcom,thermal-mitigation` (input current) | 3.0 / 1.5 / 1.0 / 0.5 A | |
| `google,thermal-mitigation` (charge current) | 3.7 / 1.85 / 0.925 / 0.5 A | |

For the 24/7 profile:
- 4.15 V is below even Battery Defender;
- 1.0 A (0.36 C) fits every zone up to 48 °C.

The stock console is `ttyMSM0` at `0xa90000`, the same port as
mainline's `serial0`.

## Verdict: conditional go

Go, on one condition: **our own kernel** (a fork of
`linux-postmarketos-qcom-sm8150`). Without it, no-go for 24/7 on a
charger. The kernel needs:
1. the `qcom_smbx` per-generation scale and the upstream fixes of 2026-08;
2. a flame battery limit of 4.15 V and 1.0 A;
3. the raw tables, `NF_TABLES_NETDEV`, the FIB expressions, a built-in
   watchdog, `RT_GROUP_SCHED` off and the lockup detectors.

Wi-Fi, thermal, UFS and the fuel gauge were good enough for a server.
USB Ethernet through a PD hub was unproven, so the uplink is Wi-Fi, with
the USB gadget as the fallback.
