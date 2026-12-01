# U-Boot

Package: [`pmaports-overlay/device/testing/u-boot-google-flame`](../pmaports-overlay/device/testing/u-boot-google-flame).
postmarketOS has no U-Boot package for flame; this one is the project's
own. It builds U-Boot from Andrew Gigena's fork
(`gitlab.com/andrewgigena/u-boot`, branch `andrew/google-flame`, commit
`0c42ac32` of 2025-07-31), following the postmarketOS wiki's installation
guide for flame. On top of that it adds three patches and a few
environment changes.

## Boot path

The stock bootloader (ABL) loads `u-boot.img` from the boot partition of
the active slot, like an Android kernel. U-Boot then:
1. arms the PMIC watchdog (`flame_pmic_wdt`, below);
2. maps the `userdata` partition as a block device (`blkmap`), because
   the image there carries its own partition table;
3. starts systemd-boot from the image's EFI system partition
   (`bootefi bootmgr`), which boots Linux.

`ci/verify-uboot.py` checks every built image:
- the Android boot image header (page size 4096, header version 0);
- the gzip'd U-Boot with the flame device tree appended;
- the `userdata` mapping in the default environment.

## Patches

| Patch | What it does |
|---|---|
| `0001-qcom-phone-boot-Nura-image-from-userdata.patch` | `preboot`: scan UFS and map `userdata` as the blkmap device `root`, as the wiki guide describes; no `usb start` at boot |
| `0002-watchdog-qcom-add-KPSS-watchdog-driver.patch` | Driver for the SoC watchdog (`qcom,kpss-wdt`), written after the Linux driver. Started at boot with a 30 s timeout (the kpss counter allows at most about 32 s) |
| `0003-spmi-msm-v5-ownership-table-and-command-timeout.patch` | SPMI arbiter v5: read the channel ownership table at `cnfg + 0x700 + 4·n` as Linux does, and give up on a command after 1 ms. Without it the first PMIC register write picked another execution environment's channel and waited forever |

The build also changes the environment (`APKBUILD` `build()`,
`flame.env`):
- `bootcmd` starts with `run flame_pmic_wdt; run flame_fastboot_check`;
- `flame-server.config` turns on the watchdog, `CMD_PMIC`, Google's USB
  IDs for fastboot and a 128 KB console record buffer. The build fails if
  kconfig drops any of these options.

## Watchdogs

- **SoC watchdog:** U-Boot starts it and leaves it running when it hands
  over to Linux. The kernel's `qcom_wdt` driver finds it running and pings
  it until something opens `/dev/watchdog0`.
  `/usr/lib/kernel-cmdline.d/90-flame-watchdog.conf` limits that time
  with `watchdog.open_timeout=180`.
- **PMIC watchdog:** `flame_pmic_wdt` writes the PM8150 PON registers
  (the same layout as PM8916):
  - S1 timer 120 s (`0x854 = 0x78`);
  - S2 timer 0;
  - hard reset (`0x856 = 7`);
  - enable (`0x857 = 0x80`).

  Linux (`pm8916_wdt`, kernel patch `1005`) finds it running and pings it
  until the `flame-watchdog.pmic` service takes over. A normal reboot
  leaves it disabled for the firmware.

The PMIC watchdog is the one that recovers the boot hangs (see
[hardware.md](hardware.md#known-problems)): in those hangs the SoC
watchdog does not reset the board. On 2026-11-21, 31 reboots in a row hit
6 boot hangs, and all six came back without help.

A consequence: U-Boot's menu and U-Boot's fastboot reset the phone after
120 seconds. The stock bootloader's fastboot (Power + Volume Down) is not
affected.

## Keys

- Volume Down while U-Boot starts: U-Boot menu.
- Power while U-Boot starts: interrupts the automatic boot (Power acts as
  Enter); U-Boot carries on by itself after 1 s (`bootretry`).

## Lab image for debugging

The subpackage `u-boot-google-flame-lab` holds `u-boot-lab.img`. It is
the same U-Boot, but it starts in U-Boot's fastboot. It is only for
`fastboot boot u-boot-lab.img`; never flash it.
- `fastboot oem run:<command>` runs a U-Boot command. A command is at most
  64 bytes; a longer one hung U-Boot's USB stack.
- `fastboot oem console` returns and clears the console log.
- `fastboot continue` boots normally.

The environment has `k`, `r` and `d`, which load the kernel, initramfs
and device tree as systemd-boot does, and `stress`, which repeats them
10 times.

`flame_fastboot_check` enters U-Boot's fastboot once when the file
`/flame-fastboot` exists on the EFI partition (`flame-boot
uboot-fastboot` creates it). **This does not work in a normal boot:**
there the stock bootloader has not set up the USB controller in device
mode, and U-Boot does not do it either. The phone then sits in fastboot
without USB until the watchdog resets it. Do not use it.

## Findings

- The UART receive line floats on this phone. With `serial` in `stdin`,
  noise on it interrupts the automatic boot: the screen shows `=>` and
  `Timeout waiting for command`, and `bootretry` carries on after 1 s. A
  test build without `serial` (2026-11-23, run from RAM only) no longer
  showed this. It still hung at boot, so the change was not adopted.
- After `fastboot flash boot`, the boot partition still holds about 37 MB
  of the stock boot image behind U-Boot. Nothing reads it.
