# pixel4flame_linux: Google Pixel 4 as a headless Linux server

Turns a Google Pixel 4 (`flame`) into a small headless Linux server that
runs 24/7 on the charger: SSH over Wi-Fi, Docker containers, no Android.

It is postmarketOS `v26.06` (Alpine 3.24, OpenRC) for the `google-flame`
port, with a patched kernel and U-Boot that make it safe to leave plugged
in, plus a configuration package for unattended operation: hardware
watchdogs, a battery temperature guard, a fallback kernel, a firewall and
a first-boot setup.

> [!WARNING]
> Installing wipes the phone, and from then on that boot slot no longer
> starts Android. This is a hobby project, not a product: read
> [the known problems](docs/hardware.md#known-problems) first. You use it
> at your own risk.

## What it does

- **Charging made safe for always-on use.** Upstream, the PM8150B charger
  driver programs the charging registers in the wrong scale. It would ask
  for 4.82 V and 3.9 A on this phone. The patched kernel charges to 4.15 V
  (about 75 %) at 1.0 A. A daemon also follows Google's temperature table
  and stops charging outside 0–55 °C. See
  [kernel patches](docs/kernel-patches.md).
- **Recovers from hangs by itself.** Two hardware watchdogs back each
  other: the SoC one, and a PMIC one that U-Boot arms before anything else
  runs. A health check fires them when SSH, the disk or the network stops
  working. A fallback kernel catches bad kernel updates.
- **Server defaults.** SSH with keys only, nftables with incoming traffic
  dropped by default, the panel switched off, zram swap, Wi-Fi through
  iwd. Docker uses overlay2 and limited logs.
- **No personal data in the image.** You log in over the USB cable,
  change the initial password, and run `sudo flame-setup` to add your SSH
  key, Wi-Fi, hostname and time zone.

## Hardware status

| Status | Hardware |
|---|---|
| Works | Boot from flash, UFS storage, USB networking, Wi-Fi (5 GHz, 2×2), charging with the patched kernel, USB-C host behind a PD hub with USB 3 (5 Gbit/s) storage, CPU thermal throttling, both watchdogs |
| Works, but switched off | Display: the panel is powered down at boot |
| Does not work | Modem (calls, SMS, mobile data), GPS, camera, audio, sensors, NFC |
| Not tested here | Bluetooth, USB Ethernet adapters |

Details, sources and the measured numbers are in
[docs/hardware.md](docs/hardware.md).

## Documentation

| Document | For |
|---|---|
| [Installation](docs/install.md) | Unlocking, flashing, first login, setup, going back to Android |
| [Running the server](docs/usage.md) | Updates, the fallback kernel, power off, alerts, Docker, logs |
| [Hardware status](docs/hardware.md) | What works, what was measured, known problems |
| [Kernel patches](docs/kernel-patches.md) | The forked `linux-postmarketos-qcom-sm8150` package |
| [U-Boot](docs/u-boot.md) | The `u-boot-google-flame` package: boot path, watchdog, debugging |
| [Building](docs/building.md) | Building the packages and the image yourself, CI, reproducibility |
| [Engineering notes](docs/notes/) | The research and bring-up log with dates and evidence |

## Repository layout

| Path | Contents |
|---|---|
| `pmaports-overlay/` | Packages that replace or extend pmaports, at the commit pinned in `pmaports.pin` |
| `pmaports-overlay/device/testing/linux-postmarketos-qcom-sm8150/` | Kernel fork: patches and a kconfig fragment for the server |
| `pmaports-overlay/device/testing/u-boot-google-flame/` | U-Boot for flame with a watchdog and the userdata boot path |
| `pmaports-overlay/main/flame-server-config/` | Device configuration and tools: `flame-setup`, `flame-update`, `flame-boot`, `flame-poweroff`, watchdogs, health check, charge guard |
| `pmaports-overlay/main/flame-docker/` | Docker set up for this device |
| `ci/` | Build, verification and release scripts, used both locally and by GitHub Actions |
| `tests/` | Tests of the device tools against fake roots, run under dash and busybox ash |
| `tools/` | Host setup and research helpers |

## Credits

Built on the work of others:
- the [postmarketOS](https://postmarketos.org) project and its
  `google-flame` port, maintained by Andrew Gigena and Vladimir Muromskii;
- the SM8150 mainline kernel, maintained by Pan Ortiz;
- U-Boot for flame by Andrew Gigena;
- the `qcom_smbx` charger driver series by Casey Connolly.

This project is not affiliated with Google or postmarketOS.

## License

The project's own files are under the [MIT license](LICENSE). Files that
come from or patch other projects keep the license of those projects:

| Files | License |
|---|---|
| Everything not listed below | MIT ([LICENSE](LICENSE)) |
| Kernel patches `pmaports-overlay/device/testing/linux-postmarketos-qcom-sm8150/1*.patch` | GPL-2.0-only, like the Linux kernel ([LICENSES/GPL-2.0.txt](LICENSES/GPL-2.0.txt)) |
| U-Boot patches `pmaports-overlay/device/testing/u-boot-google-flame/*.patch` | GPL-2.0-or-later, like U-Boot ([LICENSES/GPL-2.0.txt](LICENSES/GPL-2.0.txt)) |
| Upstream kernel patches `0*.patch`, the kernel `APKBUILD` and `config-postmarketos-qcom-sm8150.aarch64` | as in their origin: Linux (GPL-2.0-only) and pmaports (GPL-3.0, [LICENSES/GPL-3.0.txt](LICENSES/GPL-3.0.txt)) |

Each release includes the exact kernel and U-Boot sources it was built
from (`sources/` in the release).
