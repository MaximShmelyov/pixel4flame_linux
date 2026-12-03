# Hardware status

What works on the Pixel 4 (`flame`) with this project, how it was
checked, and when. "Checked" means it was checked on one phone
(Android 13 `TP1A.221005.002.B2` firmware, bootloader `c2f2-0.5-8906123`,
baseband `g8150-00123-220708-B-8810441`), with the kernel release named.
The full log is in [notes/bring-up.md](notes/bring-up.md).

## Upstream state (2026-11-19)

| Source | Revision |
|---|---|
| pmaports `v26.06` | pinned in `pmaports-overlay/pmaports.pin` |
| Kernel `soc/qualcomm-sm8150/linux` tag `v7.0.0-sm8150` | `8e126dbc4044` (mainline `v7.0` plus 97 SM8150 patches) |
| U-Boot `gitlab.com/andrewgigena/u-boot`, branch `andrew/google-flame` | `0c42ac32` (2025-07-31), still the branch tip on 2026-11-30 |
| postmarketOS wiki, `Google_Pixel_4_(google-flame)` | oldid 109631 (2026-10-14) |

The wiki lists calls, SMS, mobile data, GPS, camera, audio, sensors, NFC
and haptics as broken, and USB OTG as broken. The flame device tree had
not changed since 2025-08-08 (`e8b4605922e5`). The port works but sees
little development.

## Subsystems

| Subsystem | Status | Evidence |
|---|---|---|
| Boot (stock bootloader → U-Boot → systemd-boot → Linux 7.0) | works | from flash since 2026-11-20; SSH 45–55 s after a reboot |
| UFS storage | works | root file system on `userdata`, 48 GB |
| USB networking (NCM gadget) | works | `172.16.42.1`, used for the first login |
| Wi-Fi (WCN3990, `ath10k_snoc`) | works | firmware `WLAN.HL.3.2.0.c9-00554`; 5 GHz, 80 MHz, VHT 2×2, link up to 585 Mbit/s receive (2026-11-20) |
| Charging (PM8150B, `qcom_smbx`) | works with the patched kernel | 4.15 V / 1.0 A read back from the charger registers and sysfs (2026-11-20); see below |
| Fuel gauge (MAX17201, `max1720x`) | works | voltage, current, temperature, capacity, `charge_full` |
| CPU frequency and thermal throttling | works | schedutil; 1.79 / 2.42 / 2.84 GHz; tsens trips and hardware LMh throttling |
| SoC watchdog (`qcom-wdt`) | works | reset 30 s after the pinger was killed (2026-11-20) |
| PMIC watchdog (`pm8916-wdt`, patch `1005`) | works | resets from U-Boot and from Linux, reset reason `0x8c5 = 04` (2026-11-21) |
| Remote processors (modem, ADSP, CDSP) | run | the modem DSP is needed for Wi-Fi |
| Display (msm DRM) | works, powered down at boot | panel off through DPMS (`flame-headless`) |
| USB-C port controller (`qcom-pmic-typec`) | works with patch `1006` | before: probe failed with `-22` |
| USB host behind a PD hub | works | the hub powers the phone, the phone is the USB host (data role swap); charging at the same time (2026-11-22) |
| USB 3 | works with patches `1007`–`1010`, 5 Gbit/s | see [USB](#usb) |
| USB-C storage without a hub | works with patch `1011` | the phone supplies power; see [USB](#usb) |
| Modem, GPS, camera, audio, sensors, NFC | do not work | wiki; not needed for a server |
| Bluetooth, USB Ethernet adapters | not tested | the drivers for common adapters (`r8152`, `ax88179_178a`, CDC) are built |

## Charging

The upstream `qcom_smbx` driver programs the PM8150B charger with the
register scale of the older PMI8998. Compared with Google's downstream
driver (`qpnp-smb5.c`, `smb5_pm8150b_params`):

| Register | PM8150B scale | Upstream writes | Result on PM8150B |
|---|---|---|---|
| float voltage `0x1070` | 3.6 V + n × 10 mV | n = 122 | **4.82 V**, above the hardware maximum of 4.79 V |
| fast charge current `0x1061` | n × 50 mA | n = 78 | **3.9 A** for a 2800 mAh cell |
| input current `0x1370` | n × 50 mA | value / 25 mA | twice the request |

Patches `1001`–`1004` fix the scale, add the charge control interface and
set the battery node to 4.15 V / 1.0 A. The stock limits are 4.40 V and
2.8 A. Checked on 2026-11-20: `constant_charge_voltage` reads 4150000 and
`constant_charge_current` 1000000. The registers read `0x1070 = 0x37` and
`0x1061 = 0x14`.

Google's own charge table from the stock device tree (`dtbo.img`, entry
11) is the reference for `flame-chargectl`:
- temperature zones 0 / 10 / 20 / 42 / 46 / 48 / 55 °C;
- voltage steps 4.20 / 4.30 / 4.40 V;
- "Battery Defender" holds about 80 % after 6 hours above 35 °C.

The project's 4.15 V stays below Battery Defender's level.

The battery reports `health` = `Dead`. That is a latched minimum-voltage
alert bit (VMN) with Android's threshold. It does not affect charging.

## USB

All measurements are on kernel r117–r119, 2026-11-23, reading only (`dd
bs=4M iflag=direct`).

| Setup | Result |
|---|---|
| NVMe SSD in a USB-C enclosure (Realtek RTL9210B), straight into the phone | 5 Gbit/s over UAS, 362 MB/s steady (8 GiB). The phone supplies about 0.75 A from the battery, so this is not for 24/7 |
| The same SSD behind a USB-C hub with PD (Genesys hub, Ugreen CM195), hub on a charger | 5 Gbit/s over UAS, 345 MB/s steady; the battery charges at the same time; USB 3 came up in 3 of 3 boots |
| An enclosure with its own PD pass-through (RTL9210 + VLI billboard), straight into the phone | at boot USB 3 came up in 0 of 6 boots (the SSD was on USB 2 or missing); behind the Ugreen hub it came up in 3 of 3 |

Google limits this port to USB 3 Gen 1 (5 Gbit/s) in every stock device
tree overlay, and patch `1010` does the same. Before that limit, the
enclosure with PD pass-through reached 567–599 MB/s on Gen 2 in its first
two runs, then dropped to 2–30 MB/s; it did the same on a PC, so the drop
is in the enclosure.

## Memory

- 6 GB RAM; the kernel sees 6092 MiB, and `MemTotal` is 5399 MiB. The
  firmware carve-outs in the device tree take about 466 MiB (the modem
  alone takes 180 MiB).
- In use after boot: 204 MiB without Docker. The Docker engine adds about
  142 MiB (dockerd, containerd, shims).
- Swap: zram with zstd, about 7.9 GiB. It is compressed RAM, not extra
  memory.

## Known problems

1. **Boot hangs, about 1 boot in 5.** 5 of 23 deliberate boots on
   2026-11-23 hung before Linux. The PMIC watchdog reset every one of them,
   and the phone came back by itself after 3–6 minutes.
   - A camera caught the hang in U-Boot, right after `No RNG device`. The
     picture on the panel was cut off or shifted in every captured hang,
     which suggests the bus or memory stops, not just U-Boot.
   - The same kind of hang happened when the stock bootloader booted the
     kernel directly, without U-Boot.
   - The cause is unknown.
   - In 21 boots with the display driver disabled (`msm.modeset=0`) none
     hung. That points at the display bring-up, but it is not proof, and
     the panel cannot be powered down without the driver.
2. **One hang that no watchdog reset** (2026-11-22, with an experimental
   USB reset service, since removed). It needed a long press of the power
   button. It has not happened again.
3. **The modem DSP must not stop while Wi-Fi is bound.** That hangs the
   board, and only the PMIC watchdog resets it. The `flame-modem` service
   orders the shutdown (iwd, unbind `ath10k_snoc`, stop the DSP, then
   rmtfs). Restarting the modem on a running system is not supported:
   Wi-Fi does not come back. Reboot instead.
4. **USB 3 at boot depends on the adapter.** See [USB](#usb). Plugging the
   tested adapters in while running brought USB 3 up.
5. **`poweroff` with the cable in turns the phone back on.** Use
   `flame-poweroff` ([usage.md](usage.md#power-off)).
6. **In fastboot mode, and while switched off on a charger,** the stock
   bootloader charges to 4.4 V (4.365 V measured). The 4.15 V limit holds
   only in Linux.
7. **The display controller logs 10 `arm-smmu` context faults** at every
   boot when it takes over U-Boot's framebuffer. They show up in boots
   that succeed too. Whether they relate to problem 1 is not known.
8. **A PD hub can leave the phone as a USB device after a reboot.** Once,
   after a reboot with the hub plugged in, the phone stayed a USB device
   (`Data role mismatch`) until the hub was replugged.
9. **Syslog is kept in RAM** and lost on a hang; the kernel log of every
   boot is on disk ([usage.md](usage.md#logs)).
10. **Wi-Fi sometimes receives no broadcast or multicast frames.** Seen
    once, on 2026-12-03, in the first boot after a fresh install: the
    phone was connected (WPA2-Personal + FT) and could ping the gateway,
    but an nftables counter on `wlan0` saw no broadcast frame and nothing
    from a laptop on the same access point. Devices that start with ARP
    (a laptop opening SSH) could not reach the phone; devices the phone
    had talked to first could. Reconnecting Wi-Fi did not help, a reboot
    did. On the reconnect the kernel logged `ath10k_snoc: failed to
    install key ... -110` (a firmware command timed out). The cause is
    unknown. `flame-health` counts these frames and, after 30 minutes
    without any, resets the phone once
    ([usage.md](usage.md#watchdogs-and-the-health-check)).
11. **The Wi-Fi MAC address changes with every install.** `ath10k` logs
    `invalid MAC address; choosing random` at every boot, yet the address
    stayed the same across reboots of one install and differed between
    two installs (2026-12-01 and 2026-12-03). Why it stays is not known.
    Reserve the address on the router again after reinstalling.
