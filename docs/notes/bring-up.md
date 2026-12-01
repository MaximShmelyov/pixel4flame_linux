# Bring-up log (2026-11-20 to 2026-11-27)

What was done on the phone, what was measured and what was concluded,
in order of topic. Kernel releases are named by `pkgrel` (r101 = 7.0.0-r101),
U-Boot by its package `pkgrel`. Raw logs and photos of the screen were
kept locally and are not published.

## First boot (2026-11-20)

Image: `v26.06`, OpenRC, kernel r101, U-Boot r0. Before: bootloader
`c2f2-0.5-8906123`, baseband `g8150-00123-220708-B-8810441`, slot b
active and successful; slot a had no Android (its logical partitions in
`super` were empty).

1. `fastboot flashing unlock`: `userdata` and `metadata` erased.
2. `fastboot flash userdata google-flame.img`.
3. `fastboot boot u-boot.img`: boot from RAM, SSH after about 40 s.
4. `fastboot flash boot u-boot.img` (into `boot_b`): boot from flash, SSH
   after about 42 s.

| Subsystem | Result |
|---|---|
| Charging | `constant_charge_voltage` 4150000, `constant_charge_current` 1000000; the device tree's `constant-charge-voltage-max-microvolt` was `0x3f52f0`, so systemd-boot loaded the kernel package's DTB. The battery came from Android above 4.15 V, so charging waited (battery over-voltage detected correctly) |
| Battery (MAX17201) | 4.16–4.17 V, 67–72 %, 32–33 °C; `charge_full` 2363 of 2816 mAh (≈ 84 %). `health` = Dead: a latched VMN bit with Android's threshold; it does not affect charging |
| Remote processors | modem, cdsp, adsp running |
| Wi-Fi | `ath10k_snoc`, WCN3990 hw1.0, firmware `WLAN.HL.3.2.0.c9-00554` (2022-07-21); random MAC, no `regulatory.db` |
| Memory | `MemTotal` 5399 MiB, 204 MiB used at idle; swap 8 GB (zram plus a swap file on UFS) |
| Storage | root grown to 48.1 GB |
| Thermal | 37 zones, 32–42 °C at idle |
| cpufreq | schedutil; 1.79 / 2.42 / 2.84 GHz |
| Watchdog | `/dev/watchdog0` (`qcom-wdt`, built in) |
| Type-C | **broken**: `qcom,pmic-typec ... probe failed with error -22`, no `/sys/class/typec` |
| Display | msm DRM and the panel active, DCS backlight |

Notes from the first day:
- While the phone sits in fastboot, the stock bootloader charges with
  its own settings (up to 4.4 V).
- Holding Volume Down during `fastboot reboot` makes the bootloader return
  to fastboot at once.
- Found and fixed: `lo` was down (no `loopback`/`networking` service in
  the image), so SSH forwarding and everything on 127.0.0.1 failed. The
  clock started in 1973; ntpd fixes it once Wi-Fi is up. sshd on Alpine
  is `/usr/sbin/sshd.pam`.

## Server configuration

The device configuration became the `flame-server-config` package; the
table in [usage.md](../usage.md) describes the result. Checked on
2026-11-20:
- all services come up by themselves; a plain reboot gives SSH after
  43–44 s (6 in a row);
- the panel is off (DPMS) from boot;
- the firewall lets SSH through (first enabled with an automatic undo
  after 90 s);
- `tests/test-chargectl.sh` passes.

Before Wi-Fi worked, packages came in through an HTTP proxy on the
computer and a reverse SSH tunnel over USB (`tools/http-proxy.py`;
`sudo env http_proxy=... apk add`, because sudo-rs does not pass
`http_proxy` with `-E`).

## Watchdog

- The kpss watchdog counts 0xFFFFF ticks at 32768 Hz, so the kernel
  accepts at most 31 s and keeps 30 s for larger values
  (`drivers/watchdog/qcom-wdt.c`); the "60 s" configured at first was in
  fact 30 s. busybox does not report the `WDIOC_SETTIMEOUT` error.
- On a healthy system, `kill -KILL` of the pinger reset the board after
  about 30 s; SSH was back after 84 s.
- The watchdog stays armed through a shutdown: when the pinger closes the
  device without the magic character, the kernel pings it itself
  (`watchdog did not stop!`, `drivers/watchdog/watchdog_dev.c`). The rest
  of the shutdown has the full 30 s. Without Docker the rest takes about
  6 s. Docker is stopped earlier, while the watchdog is still pinged
  (`WATCHDOG_STOP_FIRST`), so container stop timeouts do not count
  against it.
- It does **not** catch a stop of the modem DSP while `ath10k_snoc` is
  bound: the board froze with the watchdog armed and was not reset in 5
  minutes. Nor does it catch hangs before the pinger starts.
- busybox `watchdog` pings as long as its own process lives, even with no
  network. That is why `flame-health` exists.

### flame-health (r25, 2026-11-22)

`touch /run/flame-health.fail` at 23:48:50:
- `local check fail (1/4)` to `(4/4)`, 30 s apart;
- `killing the watchdog petters` at 918 s uptime;
- 5 s later `watchdog0/1: watchdog did not stop!`;
- 29 s later `watchdog0: pretimeout event`, then the reset;
- SSH back at 23:52:22, reset reason (`PON_REASON`, 0x8c0) `01`, both
  checks `ok`.

Not tested: the network branch (iwd restart, reset after 15 minutes) and
a check stuck in D state.

### flame-kmsg (r27, 2026-11-23)

`logbookd` keeps syslog in RAM until shutdown and ramoops is empty after
a reboot, so a boot that hangs left nothing behind. `flame-kmsg` writes
`/dev/kmsg` of every boot to disk with `fsync`, plus a heartbeat every 10
s. Checked:
- a watchdog reset through `flame-health.fail`: the log reached
  `watchdog0: pretimeout event`, both pingers marked dead, and the next
  boot reported `NO clean stop`;
- a normal reboot: `shutdown: clean stop`, then records until the file
  systems were unmounted.

The `clean stop` line comes from the service's `stop()`: `killprocs`
sends SIGTERM and SIGKILL at once, and in r26 the daemon's own line did
not make it to disk.

## The shutdown hang and flame-modem (2026-11-19/20)

`reboot` hung the phone for good; the last trace line was SIGTERM to
rmtfs. `rmtfs -s` stops the modem DSP on SIGTERM (linux-msm/rmtfs,
`rproc.c`). Stopping the DSP by hand through sysfs with ath10k alive
hung the shutdown too (`stopped remote processor modem`, then nothing),
and the armed watchdog did not fire.

The working order: iwd → unbind `ath10k_snoc` → stop the DSP (0.2 s) →
rmtfs (0.1 s). Checked by hand, then 11 of 11 shutdowns clean (about 6 s)
with the `flame-modem` service.

Restarting the modem on a running system does not work: Wi-Fi does not
return (`failed to assign msa map permissions: -22`) or the board hangs.
`rc-service rmtfs restart` starts the DSP again as well. Only a reboot.

## Kernel rollback (flame-boot)

- U-Boot → systemd-boot. `loader.conf` defaults to the fallback entry;
  the EFI variable `LoaderEntryOneShot` names the new kernel. systemd-boot
  clears it when it reads it, so any failure (panic, hang, power cycle)
  ends on the fallback. After a healthy boot (sshd and an IPv4 address on
  `wlan0`), `bless` makes the new kernel the default; if unhealthy, it
  reboots after 300 s.
- U-Boot keeps EFI variables in RAM. `flame-boot` writes them to the ESP
  file named by `RTStorageVolatile` (`/boot/ubootefi.var`).
- **Proven on 2026-11-20:** `flame-boot test-panic` (`rdinit=/bin/false
  panic=5`) → panic → reboot → fallback kernel, with the alert `trial boot
  of flame-test-panic.conf FAILED`. Then `flame-boot trial pmos.conf` →
  `healthy after 10s; it is the default now`.
- Since r103 every build has its own `/lib/modules`
  (`7.0.0-sm8150-r103`). Before, two builds shared a release name, and the
  fallback kernel ran with the new kernel's modules. `snapshot` archives
  the running kernel's modules and `trial` restores them if apk removed
  them.
- Trial boots use a copy of the entry without `quiet` and with
  `earlycon=efifb keep_bootcon loglevel=7 console=tty0`, so the kernel log
  is on the screen from the start (the framebuffer at 0x9c400000 is in
  reserved memory).
- The first real upgrade (r103, 2026-11-20): the quiet trial hung early;
  after a manual power cycle the fallback came up with its restored
  modules and Wi-Fi. A verbose trial then passed and r103 became the
  default.

## U-Boot with watchdogs

### SoC watchdog (U-Boot r1, 2026-11-20)

- Patch `0002`: a `qcom-wdt` driver for U-Boot, written after the Linux
  driver. `WATCHDOG_AUTOSTART`, 30 s. At `ExitBootServices` U-Boot only
  removes devices flagged for DMA/OS_PREPARE, so the watchdog stays on
  for the kernel.
- The kernel sees it running (`WDOG_HW_RUNNING`) and pings it until
  `/dev/watchdog0` is opened, at most `watchdog.open_timeout=180`.
- Procedure: copies of `boot_a`/`boot_b` (checked against the phone), a
  test from RAM (5 minutes without a reset), then `fastboot flash boot_b`.
- `flame-boot test-watchdog` (a trial with
  `initcall_blacklist=qcom_watchdog_driver_init`, so nothing pings): a
  reset after about 30 s was expected. Instead the boot hung (see the boot
  hangs below), and there was no reset.

### Lab image (r3)

A subpackage with the same U-Boot, but `bootcmd=run fastboot; ...` and
Google's USB IDs: only for `fastboot boot`. `fastboot oem run:<cmd>`,
`fastboot oem console`, `fastboot continue`.
- A fastboot command is at most 64 bytes. A longer one hung U-Boot's USB
  stack and the watchdog rebooted the phone: the first direct proof that
  the watchdog catches a U-Boot hang.
- `oem run:run stress` (10 loads of kernel, initramfs and DTB) did not
  finish; the watchdog rebooted after about 50 s. systemd-boot's own
  timing (0.16 s for 26 MB) says 10 loads should not take 30 s, so the
  UFS read in U-Boot probably hung. Not checked further.
- Switched off on a charger, the stock bootloader charges to full
  (4.365 V). After `poweroff` the phone sits in a "half-off" state with
  a black screen and no USB; Power + Volume Down for up to 30 s brings
  fastboot.

### U-Boot r4: fastboot on request (2026-11-21)

`flame_fastboot_check` enters U-Boot's fastboot when `/flame-fastboot`
exists on the ESP (`flame-boot uboot-fastboot`). **It does not work:**
after a normal boot U-Boot reaches `flame: fastboot requested`, but no
USB device appears. In the lab the stock bootloader had set up the USB
controller (`fastboot boot`); in a normal boot nobody does. Do not use
it.

### PMIC watchdog (kernel r104, 2026-11-21)

- PM8150, PON block at 0x800, gen2 (`0x804/0x805 = 01/04`). The PMIC
  watchdog registers are those of the PM8916: S1 0x854, S2 0x855, S2_CTL
  0x856, S2_CTL2 0x857 (bit 7 enable), PET 0x858. Readable through
  `/sys/kernel/debug/regmap/0-00/registers`.
- Off before r104 (`0x857 = 00`), and no DT node. Kernel patch `1005`
  adds the node; `pm8916_wdt` loads by itself, gives `/dev/watchdog1` and
  sets `S2_CTL = 07` (hard reset).
- Proven: opened with 120 s and left unpinged, the phone restarted after
  about 120 s without a shutdown; the power-off reason (0x8c5, gen2) read
  `04` instead of `02` after `reboot`.
- After a normal reboot `0x857 = 00`: the firmware disables it, so there
  is no boot loop, and fastboot does not touch it.
- Hard hang test (modem DSP stopped with ath10k bound):
  - with the SoC watchdog on: reset after about 10 s, reason `02`;
  - with the SoC watchdog off and the PMIC one at 60 s: reset by the PMIC
    (`04`) after about 60 s.
- `flame-watchdog.pmic` (r21) pings it with 60 s and leaves it armed at
  shutdown, like the SoC watchdog.

### U-Boot r5: the PMIC watchdog from the start of the boot

- First attempt: `bootcmd=run flame_pmic_wdt; ...` with four `pmic write`
  commands. From RAM it booted once. Flashed, it hung at every boot:
  `Hit any key to stop autoboot: 0`, the `=>` prompt, after 1 s `Timeout
  waiting for command`, then nothing; the board kept restarting and
  stopping there. Rolled back to r4.
- Cause, found from RAM with the lab image one command at a time: `pmic
  dev` and `pmic read` answered, the first `pmic write` hung U-Boot for
  good. U-Boot's `drivers/spmi/spmi-msm.c` read the v5 arbiter's channel
  ownership table at `cnfg + 4·n`, Linux at `cnfg + 0x700 + 4·n`
  (`pmic_arb_apid_owner_v2`). U-Boot picked another execution
  environment's channel for writes, the arbiter ignored the command, and
  the status poll had no timeout. Reads go through the observer channel
  and were fine.
- Patch `0003`: the `0x700` offset for v5 and a 1 ms timeout on the
  status poll. From RAM all writes took about 12 ms. In U-Boot's fastboot
  the PMIC reset the board after 120 s (`04`).
- Flashed on 2026-11-21. Without the `flame-watchdog.pmic` service,
  `0x857 = 80` at 16 s (set by U-Boot): the kernel pings until
  `open_timeout`, then a `04` reset at about 190 s.
- Acceptance: 31 reboots in a row, **6 boot hangs, all reset by the PMIC
  watchdog** (about 4 minutes per cycle instead of 2), no manual resets.
  The hangs remain (about 1 in 5); only the manual reset is gone.
- Consequences: U-Boot's menu and fastboot live at most 120 s. A kernel
  without `pm8916_wdt` (r103 and older) is reset after 120 s when booted
  through r5.

## Boot hangs

Counts up to 2026-11-21:

| Boot | Total | Hung |
|---|---|---|
| Normal, old U-Boot | ~25 | 0 |
| Quiet trial of `pmos.conf`, old U-Boot | 4 | 2 |
| Trial with the log on the screen, old U-Boot | 5 | 0 |
| Any, U-Boot r1 | ~6 | 2 |

- A photo of one hang (2026-11-20 22:12): U-Boot had scanned UFS, mapped
  `userdata`, printed `Boot0000…0005 failed` and one `No RNG device`, then
  stopped. A normal boot prints that line twice (when systemd-boot starts
  and when the kernel's DTB is prepared), so this hang was before the
  kernel: in systemd-boot loading the 17 MB `linux.efi` through FAT,
  blkmap and U-Boot's UFS, or earlier.
- Another (21:33, test without `qcom_wdt`, log on screen): the kernel
  stopped at 12.45 s in the middle of `disp_cc_mdss_pclk0_clk_src: rcg
  didn't update its configuration` (`fbcon_init` →
  `msm_dsi_host_power_on`). That warning appears in every boot, so it is
  not the hang itself.
- Neither watchdog reset these hangs before r5's PMIC watchdog: either the
  hang blocks the SoC reset, or U-Boot keeps pinging while it waits.
- Ruled out: damaged kernel files (`apk audit`), a damaged boot FAT
  (`fsck.vfat -n`), a damaged EFI variable store (CRC correct).

### Reboot series and `msm.modeset=0` (2026-11-21)

A script in `/etc/local.d` logged each boot and rebooted. Kernel r103
booted directly by the stock bootloader from `boot_a`:

| Image | Boots | Hung | `clk-rcg2` warning |
|---|---|---|---|
| r103 as is | 11 | 1 | every boot |
| r103 + `msm.modeset=0` | 21 | 0 | none |

- At a hang rate of 1 in 10, 21 boots without a hang happen by chance
  about 11 % of the time: a hint, not proof.
- `msm.modeset=0` was then set everywhere (r19) and taken back (r20):
  without msm DRM nothing can power the OLED panel down. `flame-headless`
  needs the msm fbdev, simplefb cannot blank, and the panel showed noise
  permanently. Writing zeros to `/dev/fb0` changes nothing, because the
  panel runs in command mode from its own memory.
- Every direct boot reports `androidboot.bootreason=watchdog`, though
  shutdowns take seconds; probably the kernel resets through the
  watchdog. Not checked.
- The time to the `local` runlevel is either about 20 s or about 43 s.
  The cause was not found.

### 2026-11-23: counts and the camera

- 23 deliberate boots (r116–r119; with hubs, SSDs, a PC or no cable): **5
  never reached the system**, all reset by the PMIC watchdog (`0x8c5 =
  04`, back after 190–200 s; once 6 minutes). About 22 %, the same as
  before. The hangs happened with different USB hardware, so they are not
  tied to one adapter.
- Filmed at one frame per second (r119): 8 trial boots with the log on
  screen, 0 hangs; quiet boots: 8 clean, the 9th hung.
- **Where:** U-Boot's screen stood at `No RNG device` after `Loading
  Boot0000…0005 failed`; the kernel had not started. The same place as on
  2026-11-20.
- The screen also showed `Hit any key to stop autoboot: 0`, `=>` and
  `Timeout waiting for command`: input nobody typed (`stdin=serial,
  button-kbd,usbkbd`).
- A UFS timeout would print `Timedout waiting for UTP response`; it did
  not appear. The SoC watchdog (30 s) did not reset the hang, only the
  PMIC one (120 s).
- **Ruled out:** `timeout menu-disabled` in `loader.conf` (systemd-boot
  260.2 then reads no keys): the first boot with it hung.
- **UART input is real, but not the cause.** A U-Boot build without
  `serial` in `stdin`, run from RAM, no longer showed `=>` or `Timeout
  waiting for command`, while the r5 control from RAM did. So the floating
  UART interrupted the automatic boot. But that build also hung (1 of 1),
  even earlier, at `Missing RNG device for EFI_RNG_PROTOCOL`. It was not
  adopted.
- **The picture on the panel breaks in hangs.** In the hangs the last
  line was cut off, with a black band below and colour noise at the
  edges, or a grey band at the edge. Normal boots show none of this. That
  suggests the display scan-out stopped: the bus or memory, not just a
  loop in U-Boot. The same broken picture appeared in the dwc3 hangs
  (r109–r113). It would also explain why the SoC watchdog does not fire.
  Not proven.
- **Booting without U-Boot does not avoid it.** r119 booted by the stock
  bootloader (`fastboot boot`, nothing flashed): the first boot of a
  20-pair series hung on the Google logo and needed the power button.
  An earlier "1 in 32" for that path added 11 normal boots and 21 with
  `msm.modeset=0`; those cannot be counted together.
- **Common sign:** a shifted or broken picture in every captured hang,
  with U-Boot or the stock bootloader. So the hang is not tied to U-Boot
  or systemd-boot. The cause is unknown: bus or memory, hardware, the
  stock bootloader, or the kernel start. The `msm.modeset=0` series speaks
  for the display bring-up, but in the U-Boot hangs the kernel never ran.
- **Decision:** keep U-Boot r5. It has the PMIC watchdog from the start,
  and the phone comes back by itself in 3–6 minutes. The direct path has
  no such watchdog.

### The hang no watchdog reset (2026-11-22 23:18)

The first boot with an experimental service that reset the USB port once
after boot (with a hub attached) did not come back. dockerd had started;
then SSH and ping over Wi-Fi failed, the PC did not see the phone over
USB, and only a long press of the power button helped. Unknown: when it
hung, whether userspace ran, whether the watchdogs were pinged, and
whether the service was to blame (one boot, no log). The service was
removed (r24). Whether `flame-health` would help in such a hang is
unknown.

### Booting directly from the stock bootloader (2026-11-21)

An attempt to drop U-Boot and systemd-boot and use the A/B slots for
rollback:
- `tools/mkbootimg_flame.py` builds Android boot images v0 (DTB appended
  to the kernel) or v2 (DTB section), with the offsets of the stock
  `boot.img` (page 4096, kernel 0x8000, ramdisk 0x1000000, tags 0x100, DTB
  0x1f00000).
- The stock bootloader rejected images with the 7.0 kernel (`Error
  verifying the received boot.img: Invalid Parameter`), but accepted the
  same image with U-Boot in place of the kernel. The difference is
  `text_offset` in the arm64 Image header: 0x80000 in the stock kernel and
  in U-Boot, 0 in Linux since 5.8. With `text_offset = 0x80000` (the kernel
  is relocatable) the v2 image boots.
- The bootloader rewrites the command line: it appends `androidboot.*`,
  applies the dtbo overlay (`dtbo_idx=11`) and replaces `console=tty0`
  with `console=null`. It also passes its own Wi-Fi MAC address.
- Slots: the bootloader partitions of a and b matched the factory image;
  `dtbo`, `msadp` and `multiimgoem` were copied from b to a. The retry
  counter works: after failed boots slot a was marked unbootable and the
  bootloader went back to b. `fastboot boot` passes the slot suffix of
  the slot that entered fastboot.
- Missing on this path: nothing arms a watchdog before `flame-watchdog`,
  so a boot hang needs the power button. Rollback and updates
  (`flame-boot`, `flame-update`) only serve the U-Boot path. The path was
  not adopted.

## USB-C

### The port controller (kernel r105, 2026-11-22)

- Before r105: `qcom,pmic-typec ... probe ... failed with error -22`. The
  flame DT has `sink-vdos` without `sink-vdos-v1`, and
  `tcpm_fw_get_snk_vdos()` (7.0) then requires both. Patch `1006` drops
  `sink-vdos` and keeps only 5 V / 3 A in `sink-pdos`.
- On the phone: `port0` and a partner, data role device, power role sink,
  3.0 A, USB networking working.
- **Host mode behind a PD hub** (power into the hub's PD port): the hub
  is the source, the phone the sink. The hub asked for a data role swap,
  tcpm accepted, the phone became the host. xHCI found the hub, a card
  reader and a mouse receiver, and the battery charged at the same time.
- **USB 3 did not work**: bus 2 empty, everything at 480 Mbit/s.

### USB 3 (kernel r106–r119)

The flame DT disables USB 3 on purpose (`qcom,select-utmi-as-pipe-clk`,
dwc3 with only the USB 2 PHY, the QMP PHY commented out "When enabled the
kernel crash"). Trial boots, each time with the fallback kernel to return
to:

| Kernel | Enabled | Result |
|---|---|---|
| r106 | PHY, connector `port@1` ↔ PHY, dwc3 with the USB 3 PHY | hung twice (screen flooded with colour) |
| r107 | PHY and `port@1` | hung |
| r108 | the same, `dispcc` without the PHY's DisplayPort clock parents | **boots** |
| r109 | r108 plus dwc3 with the USB 3 PHY | hung |

- The `dispcc` parents were not the cause after all: on 2026-11-24, six
  r119 boots with them came up. The earlier conclusion rested on one r107
  boot. They stay removed, since DisplayPort is not used.
- **The r109 hang (found 2026-11-22):** the SoC has DWC_usb31 1.70a.
  `dwc3_core_init()` writes `LLUCTL` (0xd024) for DWC31 when
  `maximum_speed == super-speed`. The Qualcomm DT maps the dwc3 core with
  a 0xcd00-byte window. Other boards do not set `maximum-speed` and skip
  that block. Found by tracing r112/r113 with markers on the screen.
- Patches `1007` (PHY, `port@1`, orientation switch, dwc3 `super-speed`,
  `dispcc` without the DP parents) and `1008` (skip `LLUCTL` outside the
  window). r115 added `CONFIG_USB_UAS=y`.
- Hotplug (r114, r115): a USB 3.1 hub and card reader at 5000M; an NVMe
  enclosure with PD pass-through (Realtek RTL9210) at 10000M (Gen 2) in
  both orientations, over UAS from r115. Unplugging and plugging new hubs
  (dwc3 re-initialisation) did not hang.
- Reads (2 GiB): 237–258 MB/s over BOT (r114), 567–599 MB/s over UAS
  (r115) in the first two runs, then 2–30 MB/s with no errors. The same
  enclosure on a PC (Windows, 60 s): 740–764 MiB/s for 2 s, then 4–24
  MiB/s. **The drop is in the enclosure, not the phone.**
- **Gen 2 is not what Google ships (r117):** every one of the 12 stock
  DTBOs sets `maximum-speed = "super-speed"` on `dwc3@a600000` (the SoC
  base says `super-speed-plus`). Patch `1010` maps the window as 0xd100,
  so `LLUCTL` is mapped and dwc3 forces Gen 1 as the stock kernel does.
  The write to `LLUCTL` then works, so the r109 hang was the access
  outside the mapped window (not seen directly). Hotplugged SSD at 5000M.

### USB 3 at boot

- **With the PD pass-through enclosure plugged in at boot, USB 3 did not
  come up:** the SSD on USB 2 or missing, the USB 3 port in `RxDetect`.
  Switching `usb_role` did not help; replugging did.
- Before r116 a software port reset (`port_type` sink → dual) did
  nothing: `set_cc(OPEN)` on the PM8150B did not open CC, so the hub
  never saw a detach. Patch `1009` (r116) writes `TYPEC_DISABLE_CMD`;
  now the hub drops VBUS and negotiates again. It did not fix USB 3 at
  boot. The reset helped once (2026-11-22) and 0 of 5 times (2026-11-23).
  It is not a workaround.
- Series on 2026-11-23: the PD enclosure, r116, 0 of 3 boots with USB 3;
  r117, 0 of 3. A Genesys hub (`05e3:0626`) with a card reader, r116: 3 of
  3 boots with USB 3. So the phone can bring USB 3 up at boot; the PD
  enclosure plugged straight in is the problem. The enclosure asks for the
  data role swap 0.4–0.6 s after `SNK_READY`, the Genesys hub after 2 s;
  whether that matters is not known.

### USB storage without a hub: the phone as the source (r117–r119)

- A plain USB-C SSD (RTL9210B-CG, Phison NVMe, 896 mA) was not seen at
  all: the port waited, VBUS off. VBUS read **1.44 V**, above the 0.8 V
  of vSafe0V. The phone itself fed it: with the role switch at "none",
  dwc3 stayed a device with the D+ pull-up on, and that powered the SSD
  through the data lines. `echo disconnect >
  /sys/class/udc/a600000.usb/soft_connect` made the phone the source
  within 1 s: VBUS 5.00 V. The "water" bit in `MISC_STATUS` was not
  involved.
- Then: 5000M over UAS, reading 8 GiB at **361.6 MB/s** (358–373 MB/s per
  second), VBUS 4.995–4.998 V, no errors. The battery supplies about
  0.75 A under load (0.45 A without): not for 24/7.
- **Patch `1011` (r119):** with the role switch at "none", dwc3 stays a
  device but tells the UDC core that VBUS is absent, which takes the
  pull-up off. Checked on 2026-11-23: boot with a PC cable (USB network
  and SSH work), the SSD hotplugged after it came up in 0.2 s at 5000M,
  and the PC cable after it brought the USB network back.
- An r118 variant (`role-switch-default-mode = "host"`) was dropped.

### Working combinations (r119, 2026-11-23)

- **A USB-C hub with PD (Ugreen CM195) and the plain SSD in its port:**
  the phone is host and sink. Reading 8 GiB: **344.9 MB/s** (342–351 per
  second), VBUS 4.82–4.90 V, battery current +0.12 A (charging), no
  errors. Boots: **3 of 3** with USB 3, back after 56, 60 and 193 s (the
  third after a PMIC reset).
- **The PD enclosure behind the same hub:** 5000M over UAS, reading 8 GiB
  at 179.3 MB/s on average (38–347 per second), no errors. Boots: 3 of 3
  with USB 3, back after 54–64 s. Straight into the phone it never came up
  on USB 3 at boot, so the problem is the pair "enclosure – phone
  directly".
- After a reboot with a PD hub, the phone once stayed a device (`Data
  role mismatch, initiating error recovery`, no PD) until the hub was
  replugged; another reboot came up as host.

Hardware used: a Hagibis MC200 Pro enclosure (PD pass-through; RTL9210,
VLI billboard, a USB 2 hub inside) with a 512 GB NVMe; a Hagibis 2230
enclosure (RTL9210B-CG) with a 512 GB NVMe; a Ugreen CM195 hub (Genesys
`05e3:0610`/`0626`, card reader `05e3:0749`).

## Power off

- **With USB connected, `poweroff` does not keep the phone off:** the
  PMIC switches it on for charging, the stock bootloader boots `boot_b`
  in "charger mode", and U-Boot does not tell that mode apart and boots
  Linux (2026-11-20). The watchdogs are not involved: the same happens
  with them stopped.
- **`flame-poweroff`** (r28, 2026-11-24): waits for the cable to be
  unplugged, stops Docker, `flame-health` and both watchdogs, reads back
  `0x857` (must be off), then `poweroff`. On any failure it starts
  everything again.
- Checked on 2026-11-24:
  - `tests/test-poweroff.sh` passes (dash, and busybox on the phone);
  - on the real services with `POWEROFF=/bin/false`: the watchdogs went
    off (`0x857` off), then everything was started again (`0x857 = 80`);
    Ctrl-C and a dropped SSH with the cable in were handled.
- A real power-off on 2026-11-24, cable unplugged first:
  - started 12:44:19, `poweroff` at 12:44:42;
  - no answer over Wi-Fi or USB from 12:44:48 to 12:48:22;
  - with the cable plugged in, it switched itself on (kernel start about
    12:49:05);
  - the log: `clean stop`, Wi-Fi and the DSP stopped, file systems
    unmounted; reasons `0x8c0 = 40`, `0x8c5 = 02`.
- On 2026-11-27 the cable was unplugged during the wait, and the phone
  stayed off as well.
- The price: with the watchdogs stopped, nothing resets a shutdown that
  hangs.
- Switching on "by charger" after a `poweroff` with USB was kept: for a
  server that is useful.

## Docker (flame-docker, 2026-11-20)

- Docker 29 with compose and buildx from Alpine 3.24 community.
- Firewall backend iptables-nft (Docker 29's nftables backend is
  experimental). Published ports and Compose networks (`br-*`) are
  forwarded by `/etc/nftables.d/60_docker.nft`; postmarketOS's own Docker
  snippet only covers `docker*`.
- Checked:
  - `docker info` shows cgroup v2, overlay2, the `local` log driver and
    the iptables backend;
  - DNS and HTTP work from containers, Compose networks included;
  - a port published with `-p 18080:8080` answers over Wi-Fi, and an
    unpublished one is closed;
  - `--memory` and `--pids-limit` show up in the cgroup;
  - `rc-service nftables restart` restarts Docker and the rules come
    back;
  - a container with `--restart unless-stopped` comes up after a reboot
    (51–52 s), with DNS;
  - a container that ignores SIGTERM: Docker stopped in 11.4 s (10 s
    container limit), then the watchdog was armed and the rest took 6.5 s.
- `CONFIG_NF_CT_NETLINK=m` (r103) removed `Failed to delete conntrack
  state`.
- Harmless dockerd warnings: no fsverity, no IPsec modules (only for
  encrypted swarm overlays).

## Updates (flame-update)

- `flame-update --check` runs nightly and alerts only when the set of
  updates changes.
- The kernel is pinned by checksum in `world` (installed from a file),
  systemd-boot by version.
- Checked: `--check`, the systemd-boot pin, and a run without updates.
  The path with real updates had not run yet, because no updates
  appeared.

## Charging observations

- In the constant-voltage phase the PMIC holds the system at 4.15 V.
  While the battery is above that (after the stock bootloader charged it
  to about 4.17 V in fastboot), it supplies the load and the battery
  over-voltage flag (`STATUS_2` bit 1) is set. This clears by itself.
- The PM8150B encodes `BATTERY_CHARGER_STATUS_1` differently from the
  PMI8998; patch `1004` (r103) fixes the decoding.

## Memory (r119, 2026-11-24)

- The kernel sees 6238208 KB (6092 MiB); 720280 KB are reserved,
  including 32 MiB of CMA. `MemTotal` is 5528364 KB (5399 MiB).
- Anonymous memory (PSS): the system 23 MiB, the Docker engine (dockerd,
  containerd, shim, docker-proxy) 142 MiB.
- With a few containers (speech-to-text, text-to-speech, wake word, an
  agent, an LLM server without a model): 4169 MiB available. With a 3.5 GB
  model loaded (container limit 3.9 GiB): 580–590 MiB available.
- Swap is zram, 7.9 GiB (zstd, swappiness 180): compressed RAM, not
  additional memory.
