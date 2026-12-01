# Security

## Reporting a problem

Please report security problems privately through GitHub's "Report a
vulnerability" form on this repository (Security → Advisories), not in a
public issue. Describe what is affected, how to reproduce it, and which
release or commit you use. You get an answer within two weeks; this is a
hobby project without a support team.

## Scope

In scope: what this repository adds, i.e. the `flame-*` packages, the
first-boot setup, the image build and its defaults (SSH, firewall, sudo,
Docker), the kernel and U-Boot patches, and the CI and release process.

Problems in postmarketOS, Alpine, the Linux kernel, U-Boot or Docker
themselves belong to those projects; if one of them affects this image
in a particular way, a report here is still welcome.

## What to know before running it

- The image ships with the login `user` and the public initial password
  `flame`. It must be changed at the first login, and password login is
  only allowed on the USB cable (`172.16.42.1`). Add an SSH key with
  `flame-setup` and turn the USB password login off.
- An unlocked bootloader has no verified boot: anyone with physical
  access can flash the phone or read its storage. The storage is not
  encrypted.
- Release packages are signed with the project's key; the image trusts
  it. Check downloads against `SHA256SUMS` from the release page. The
  key is `pixel4flame-6b0f2470.rsa.pub` (in every release and on the apk
  repository site), SHA-256
  `76db7b8218da019f35026d880abec06bdaee883a43972d780a427745b5882077`.
- `flame-setup --docker-group yes` and `--sudo-nopasswd yes` trade
  security for convenience: the first is equivalent to root access.
