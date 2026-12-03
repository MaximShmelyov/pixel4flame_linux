# Installation

This guide puts the release image on a Pixel 4 and brings it up as a
server. Plan about an hour. Steps marked **Wipes data** cannot be undone.

## What you need

- A **Google Pixel 4** (`flame`). The Pixel 4 XL (`coral`) is a different
  device and is not supported.
- A bootloader that can be unlocked. Carrier-locked phones (where "OEM
  unlocking" stays greyed out in Android) cannot run this.
- Android 13 **TP1A.221005.002.B2** (February 2023, the final release) on
  the phone. The Linux firmware loaders read the modem, DSP and Wi-Fi
  firmware from the stock partitions, so these have to be intact and of
  this build. If the phone runs anything else, flash the factory image
  first (from Google's factory images page or flash.android.com).
- A computer with `fastboot` and `ssh`. `fastboot` comes with Android SDK
  Platform-Tools (version 35 or newer). On Windows, `winget install
  Google.PlatformTools` installs it; if Windows does not see the phone in
  fastboot mode, install the Google USB Driver.
- A USB-C cable. For 24/7 use, a USB power supply or a USB-C hub with
  power delivery.
- The release files from the
  [releases page](https://github.com/MaximShmelyov/pixel4flame_linux/releases):
  `google-flame.img.xz`, `u-boot.img` and `SHA256SUMS`.

## 1. Check and unpack the release files

Linux and macOS:

```sh
sha256sum -c SHA256SUMS --ignore-missing
xz -d google-flame.img.xz
```

Windows (PowerShell, in the download folder):

```powershell
Get-FileHash google-flame.img.xz, u-boot.img | Format-Table Hash, Path
Select-String -Path SHA256SUMS -Pattern 'google-flame.img.xz|u-boot.img$'
```

The hashes must match the lines from `SHA256SUMS` (PowerShell prints them
in upper case). Then unpack `google-flame.img.xz` with 7-Zip ("Extract
here").

The unpacked `google-flame.img` is the file for step 5, about 1.5 GB. The root file system
grows to fill the `userdata` partition (about 48 GB) on the first boot.

## 2. Prepare Android

1. Charge the battery to 40–60 %.
2. Settings → About phone: check the build number
   (`TP1A.221005.002.B2`), then tap it seven times to enable the developer
   options.
3. Settings → System → Developer options: turn on **OEM unlocking**.

## 3. Enter fastboot mode

Power the phone off. Hold **Power + Volume Down** until the fastboot
screen appears, then connect the cable.

```sh
fastboot devices
fastboot getvar product
fastboot getvar current-slot
```

`product` must be `flame`. Note the current slot (`a` or `b`): the
U-Boot step below replaces the Android kernel of this slot.

## 4. Unlock the bootloader — **Wipes data**

```sh
fastboot flashing unlock
```

Confirm on the phone with the volume and power buttons.

This erases `userdata` and `metadata`: every app, account, photo and
setting. The firmware partitions (bootloader, modem, `super`) are not
touched.

## 5. Write the image to userdata — **Wipes data**

```sh
fastboot flash userdata google-flame.img
```

`google-flame.img` is the file unpacked in step 1. The image holds its
own partition table: a FAT boot partition with systemd-boot, the kernel
and the device tree, and an ext4 root partition. `fastboot` first prints
`Invalid sparse file format at header magic`: that is expected for a
plain image, which `fastboot` then splits into sparse chunks by itself.
Each `Sending` and `Writing` line must end in `OKAY`.

## 6. Test boot from RAM

```sh
fastboot boot u-boot.img
```

This starts U-Boot from RAM without writing anything. U-Boot finds the
image in `userdata` and boots Linux through systemd-boot. If anything
goes wrong, a reboot brings back the unchanged phone.

About 40 seconds later the computer gets a new USB network adapter. The
phone is `172.16.42.1` and hands the computer `172.16.42.2` by DHCP.

## 7. First login

```sh
ssh user@172.16.42.1
```

The initial password is `flame`. It has expired, so the first login asks
for it once more and then for a new password. Password login works only
over the USB cable; SSH over the network accepts keys only.

## 8. Set up the server

```sh
sudo flame-setup
```

It shows the current settings and asks for each one; Enter keeps a
setting:

| Setting | Notes |
|---|---|
| SSH public key | Paste one line, e.g. the contents of `~/.ssh/id_ed25519.pub` |
| Hostname | Default `flame` |
| Time zone | `Area/City`, default `UTC` |
| Wi-Fi country | The two-letter code of the country the phone runs in (e.g. `DE`). It sets the allowed channels and transmit power. Without it the kernel starts from the restrictive world domain (`00`) |
| Wi-Fi network | Name and passphrase; stored by iwd, which reconnects by itself |
| sudo without a password | Off by default |
| docker without sudo | Membership in the `docker` group, equivalent to root; off by default |
| Password login over USB | Turn it off once your key works |

Every setting also has an option for scripts and later changes; see
`flame-setup --help` and `flame-setup --status`.

Before turning off the password login, open a second terminal and check
that the key works: `ssh user@172.16.42.1`. After a reboot with the
country set, the Wi-Fi address is in `ip -4 addr show wlan0`; reserve it
on your router. The Wi-Fi MAC address is new with every install, so after
a reinstall the reservation has to be made again.

If the phone does not answer over Wi-Fi from your computer while the USB
login works, see problem 10 in the
[known problems](hardware.md#known-problems): a reboot fixes it.

## 9. Make U-Boot permanent

So far the phone runs U-Boot from RAM; a reboot would start Android's
kernel. Write U-Boot to the boot partition of the current slot:

1. Run `sudo sync` on the phone.
2. Hold **Power + Volume Down** until the fastboot screen appears (up to
   30 seconds). Release Volume Down once it is there.
3. On the computer:

```sh
fastboot flash boot u-boot.img
fastboot reboot
```

This overwrites the Android kernel of the current slot: that slot no
longer starts Android. The other slot and all other partitions stay as
they are.

Do not hold Volume Down during `fastboot reboot`, or the phone goes
straight back to fastboot.

## 10. Check

After about a minute, log in over Wi-Fi with your key and look at the
services:

```sh
ssh user@<address>
rc-status
cat /run/flame-chargectl.status
```

From now on see [Running the server](usage.md).

## Notes

- In fastboot mode the stock bootloader charges with Android's settings,
  up to 4.4 V. The 4.15 V limit applies only while Linux runs.
- `poweroff` with the cable plugged in turns the phone back on: use
  `flame-poweroff` ([Running the server](usage.md#power-off)).
- Holding Volume Down while U-Boot starts opens the U-Boot menu. U-Boot
  arms the PMIC watchdog first, so the menu and U-Boot's own fastboot reset
  the phone after 120 seconds.

## Going back to Android

1. Enter fastboot mode (Power + Volume Down).
2. Flash the factory image of `TP1A.221005.002.B2` with its `flash-all`
   script. It writes the bootloader, radio and system images and wipes
   `userdata`.
3. Lock the bootloader (`fastboot flashing lock`) **only after** Android
   has fully booted from the stock images. Locking with anything else on
   the phone can leave it unable to boot, and "OEM unlocking" can only be
   switched from a running Android.
