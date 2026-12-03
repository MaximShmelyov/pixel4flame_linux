# Running the server

Everything here comes from the `flame-server-config` and `flame-docker`
packages. The commands are in `/usr/sbin` and run as root (`sudo`).

## Access

- **Wi-Fi:** `ssh user@<address>`, keys only.
- **USB cable:** the phone is always `172.16.42.1` on the USB network.
  This also works when Wi-Fi is down. Password login over USB is allowed
  until you turn it off with `flame-setup --usb-password no`.
- `flame-setup --status` shows the settings from the first-boot setup;
  `flame-setup --help` lists the options to change them.

## Updates

`flame-update --check` runs every night and raises an `info` alert when
the set of available updates changes. Updating is up to you:

```sh
sudo flame-update        # asks before upgrading; -y does not ask
sudo reboot              # loads the updated libraries and services
```

`flame-update`:
1. runs the hooks in `/etc/flame/pre-update.d` in name order (a backup,
   for example); a failing hook stops the update, `--no-hooks` skips them;
2. makes the running kernel the fallback (`flame-boot snapshot`);
3. runs `apk upgrade`;
4. if `/boot` changed (kernel, initramfs, device tree, systemd-boot),
   arms a trial boot of the new kernel (see below).

The image lists the project's apk repository in `/etc/apk/repositories`:
`https://maximshmelyov.github.io/pixel4flame_linux/v26.06`. It is
published with each release, signed with the release key that the image
trusts, so new versions of `flame-server-config` and `flame-docker` come
with `flame-update`.

Two packages are held on purpose:
- **The kernel** is pinned at its version in `/etc/apk/world`
  (`linux-postmarketos-qcom-sm8150=<version>`), so neither the
  postmarketOS kernel nor a new release kernel replaces it unasked.
  Install a new kernel from a release with `sudo flame-boot
  kernel-upgrade <kernel .apk>` (the `.apk` from the release page): it
  saves the fallback, installs the package and arms a trial boot. Do not
  run `apk add linux-postmarketos-qcom-sm8150` without a version: that
  replaces the pin, and apk takes the highest version from any
  repository.
- **systemd-boot** is held at its version. A broken boot loader is the
  one failure the fallback kernel cannot catch, so upgrade it on purpose,
  with the phone at hand: `sudo apk add systemd-boot=<version>`.

## The fallback kernel

The boot chain is: stock bootloader → U-Boot (boot partition) →
systemd-boot (in the image) → Linux. `flame-boot` keeps a copy of a
known-good kernel and tries new kernels exactly once:

| Command | Does |
|---|---|
| `flame-boot status` | The main entry, the fallback and a pending trial |
| `flame-boot snapshot` | Makes the running kernel the fallback (with its modules) |
| `flame-boot trial [entry]` | The next boot tries the entry once; every later boot uses the fallback until the trial is confirmed |
| `flame-boot kernel-upgrade <apk>` | snapshot, `apk add`, trial |

After a trial boot the `flame-boot-bless` service checks the system (sshd
running, an IPv4 address on `wlan0`). A healthy trial makes the new
kernel the default. Otherwise the phone reboots after 300 seconds into
the fallback. A trial that panics or hangs ends on the fallback too,
after a watchdog reset or a power cycle. Trial boots print the kernel log
on the screen from the first moment, so the screen shows where a hang
happened.

## Watchdogs and the health check

Two hardware watchdogs reset the phone when the system stops:

| Watchdog | Armed by | Timeout | Pinged by |
|---|---|---|---|
| SoC (APSS, `qcom-wdt`, `/dev/watchdog0`) | U-Boot | 30 s | the kernel during boot, then the `flame-watchdog` service |
| PMIC (`pm8916-wdt`, `/dev/watchdog1`) | U-Boot, before anything else | 120 s in U-Boot, 60 s in Linux | the kernel during boot, then `flame-watchdog.pmic` |

The PMIC watchdog also resets hangs that block the SoC watchdog (see
[hardware.md](hardware.md#known-problems)). Both stay armed during a
shutdown, so a hanging shutdown is reset too.

The `flame-health` service checks every 30 seconds that sshd answers on
`127.0.0.1:22` and that the root file system takes a write and an
`fsync`. After four failed rounds in a row (2 minutes), it raises a
`crit` alert and kills both watchdog pingers, and the watchdogs reset the
board. The network counts only once it has worked in this boot:
- after 5 minutes without an IPv4 address on `wlan0` or a gateway that
  answers ping, iwd is restarted;
- after 15 minutes the phone is reset.

So with the router off, the phone reboots once, not in a loop.

While the network check passes, `flame-health` also counts the broadcast
and multicast frames that arrive on `wlan0` (an nftables counter in the
table `netdev flame_health`). Wi-Fi sometimes stops receiving them
([hardware.md](hardware.md#known-problems), problem 10), and then other
devices cannot find the phone:
- after 15 minutes without any, a `warning` alert;
- after 30 minutes the phone is reset, but not if the previous boot ended
  the same way (then a `crit` alert only).

Thresholds are in `/etc/conf.d/flame-health`; `NET_RESTART_AFTER=0` and
`NET_REBOOT_AFTER=0` switch the network steps off, `BCAST_ALERT_AFTER=0`
and `BCAST_REBOOT_AFTER=0` the Wi-Fi frame steps.

## Charging

The kernel limits charging to 4.15 V and 1.0 A. The `flame-chargectl`
service follows the stock Pixel 4 temperature table with lower currents:

| Battery temperature | Charging |
|---|---|
| below 0 °C | off (the phone runs from USB power) |
| 0–10 °C | 0.5 A |
| 10–42 °C | 1.0 A |
| 42–48 °C | 0.7 A |
| 48–55 °C | 0.5 A |
| above 55 °C | off |

Alerts: `warning` at 50 °C, `crit` at 60 °C, and an orderly power-off at
62 °C. On battery power it warns below 30 % and powers off below 8 %. It
also alerts when USB power is lost. The settings are in
`/etc/conf.d/flame-chargectl`. The current state is in
`/run/flame-chargectl.status`.

The battery itself is in `/sys/class/power_supply/max1720x` (voltage,
current, temperature, capacity); the charger in
`/sys/class/power_supply/pm8150b-charger`.

## Power off

Plain `poweroff` does not keep the phone off:
- with USB power connected, the PMIC turns it on again at once;
- the watchdogs stay armed through a shutdown on purpose.

Use `flame-poweroff` instead:

```sh
ssh user@<address> sudo flame-poweroff
```

It waits until the USB cable is unplugged (up to 300 s, `-w SECONDS`),
stops Docker, the health check and both watchdogs, checks that the PMIC
watchdog is really off, and powers off. If something does not stop, or the
cable comes back, it starts everything again and the phone stays on.
- A job that holds a lock in `/run/flame/busy` or a running `apk` makes it
  refuse; `-f` ignores that.
- `-n` only reports what it would do; `-c` (or Ctrl-C) cancels the wait.
- It runs in its own session, so losing the SSH connection when the cable
  is unplugged does not stop it.

To switch the phone on again, plug in the cable (it usually starts by
itself) or press the power button briefly.

## Alerts

The flame tools raise alerts with a severity of `info`, `warning` or
`crit`. Alerts always go to syslog: `logread -n 20000 | grep ALERT`.

Every executable file in `/etc/flame/alert.d` is also run for each alert
as `<hook> <severity> <tag> <message>`. Use it for push notifications;
`/etc/flame/alert.d/README` has an example. Test with:

```sh
flame-alert info "test from $(hostname)"
```

## Logs

- `logread -n 20000`: syslog. It is kept in RAM (8 MB) and written to
  `/var/log/logbookd.db` only at a clean shutdown, so a hang loses the
  current boot's syslog.
- `/var/log/flame-kmsg/boot-NNNNN.log`: the kernel log of each of the last
  20 boots, written to disk with `fsync`. A line every 10 seconds records
  the watchdog pingers, Wi-Fi and USB. A file without a `clean stop` line
  belongs to a boot that ended in a hang or a reset.

## Docker

`flame-docker` installs Docker with compose and buildx. It starts after
the firewall and once a default route and a name server exist.
`/etc/docker/daemon.json`:
- overlay2 storage;
- `local` logs, 3 × 10 MB per container;
- networks from `172.20.0.0/14` in /24 blocks, clear of the USB network
  and the usual home networks.

- Published ports (`-p`) are reachable from the network; nothing else is.
- After changing firewall rules use `rc-service nftables restart`, which
  restarts Docker as well. `reload` flushes Docker's tables without
  restarting it.
- Not opened by the firewall: containers with `--network host`, and
  access from Compose networks (`br-*`) to services on the host.
- `flame-setup --docker-group yes` lets the login user run `docker`
  without sudo. That is equivalent to root access.

## Firewall

nftables with postmarketOS's rules: incoming traffic is dropped except SSH
and the USB network; the DHCP server answers only on `usb*`. The
AusweisApp2 and Wi-Fi hotspot rules of postmarketOS are left out. Add
your own rules as files in `/etc/nftables.d/`, then run `rc-service
nftables restart`.

## Wi-Fi

iwd handles Wi-Fi, DHCP and DNS. Power saving is off: with it on, the
access point buffers incoming frames for the sleeping phone, which gave 1–2
seconds of latency and dropped incoming SSH connections. Use `flame-setup --wifi SSID` to add a
network, `iwctl station wlan0 show` for the state, and `flame-setup
--wifi-country CC` for the regulatory domain.

## Display

The panel is powered down at boot by `flame-headless`. `rc-service
flame-headless stop` turns it on, `start` turns it off again.

## Storage over USB

USB 3 storage works behind a USB-C hub with power delivery: the hub
powers the phone and the phone is the USB host. Measured read speeds are
in [hardware.md](hardware.md#usb).
