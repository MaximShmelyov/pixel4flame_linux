# Building

Everything in a release is built by GitHub Actions with the scripts in
`ci/`. The same scripts build locally, and the same commit gives the same
bytes (see [Reproducibility](#reproducibility)).

## Host

A Linux x86_64 machine, or WSL 2 on Windows (Ubuntu), with about 25 GB
free on an ext4 file system. The kernel build cross-compiles for
aarch64; pmbootstrap runs it in Alpine chroots.

One-time setup on WSL, from Windows (installs the host packages and gives
the WSL user passwordless sudo, which pmbootstrap needs for its chroots):

```powershell
wsl -d Ubuntu -u root -- sh <repo>/tools/wsl-setup.sh <wsl-user>
```

`<repo>` is the checkout as WSL sees it (`/mnt/c/...` for `C:\...`). On
another Linux, install the same packages (`git`, `kpartx`, `openssl`,
`python3`, `device-tree-compiler`) and make sure `sudo` works without a
password prompt.

The scripts fetch pmbootstrap 3.12.1 and pmaports at the commit pinned in
`pmaports-overlay/pmaports.pin`, and copy `pmaports-overlay/` on top.

## Scripts

| Script | Builds | Output in `$OUT_DIR` (default `out/`) |
|---|---|---|
| `ci/build-package.sh <name>` | one package of the overlay, e.g. `flame-server-config` | the `.apk` |
| `ci/build-uboot.sh` | `u-boot-google-flame`, then checks the images (`ci/verify-uboot.py`) | `u-boot.img`, `u-boot-lab.img`, configs |
| `ci/build-kernel.sh` | the kernel package, then checks it (`ci/verify-kernel.sh`) | the `.apk`, `config`, the flame DTB and DTS, the kconfig check log |
| `ci/build-image.sh` | the image with all of the above | `google-flame.img`, `u-boot.img`, `image-manifest.txt` |
| `ci/collect-release.sh` | the release files from a finished build | `$DIST_DIR` |

`ci/verify-kernel.sh` checks:
- that the flame DTB has the charging profile;
- that every line of `server.config` made it into the final config;
- that `pmbootstrap kconfig check` passes for the containers, nftables and
  zram categories.

Example, from Windows:

```powershell
wsl -d Ubuntu -- sh <repo>/ci/build-kernel.sh
```

The environment variables and their defaults are at the top of each
script: `PMB_DIR`, `PMAPORTS_DIR`, `PMB_WORK` (the pmbootstrap work
directory, on ext4), `OUT_DIR`, `PMB_CCACHE`.

### The image

`ci/build-image.sh` builds the generic image by default, as in a release:
- login `user` with the expired initial password `flame`;
- password login only over USB;
- no SSH key, `machine-id` or SSH host keys: each phone makes its own at
  the first boot.

`ci/verify-image.py` checks the finished image for all of this. With
`PMB_SSH_KEY_GLOB` set to public key files, it builds a personal image
instead: the keys are authorized and password login is off. `PMB_HOSTNAME`,
`PMB_TIMEZONE` and `PMB_USER` set the rest. The script needs `sudo` for a
loop mount.

## Tests and checks

| Command | Checks |
|---|---|
| `sudo sh ci/run-tests.sh` | `tests/test-*.sh` under dash and busybox ash: the charge guard, `flame-poweroff` and `flame-setup` against fake sysfs and fake roots |
| `sh ci/shellcheck.sh` | every shell script; errors fail, warnings are listed |
| `sh ci/check-policy.sh` | English only and no personal data: no private network or MAC addresses, personal paths or e-mail addresses |

## CI

| Workflow | When | What |
|---|---|---|
| `checks` | every push and pull request | policy, tests, shellcheck, Python syntax |
| `build` | manual dispatch; tags `v*` | packages, U-Boot, kernel, image, release files; a tag also creates a draft release |
| `pages` | a release is published; manual dispatch with a tag (drafts too) | the apk repository of that release on GitHub Pages |

A `build` run takes about 3 hours with an empty cache. Manual runs keep
the kernel's ccache between runs; tag builds run without it (see below).

A release goes like this: push a tag `vX.Y.Z`; `build` creates a draft
release with the files below; check it, then publish it, and `pages`
puts its packages at `https://maximshmelyov.github.io/pixel4flame_linux/`
(`<channel>/aarch64/` and `keys/`). The image lists
`<that address>/<channel>` in `/etc/apk/repositories` and pins the
kernel at its version in `/etc/apk/world`, so `flame-update` brings new
flame-* packages but never a kernel by itself. `FLAME_APK_REPO` sets the
address for `ci/build-image.sh` (a fork has its own; empty leaves the
line out).

### Release files

| Path | Contents |
|---|---|
| `google-flame.img.xz` | the image, for `userdata` |
| `u-boot.img` | for the `boot` partition |
| `image-manifest.txt` | every package in the image with its version, the services, the boot entries |
| `repo/<channel>/aarch64/` | the project's packages and `APKINDEX.tar.gz`, signed |
| `keys/*.rsa.pub` | the public key that signed them |
| `kernel/config`, `kernel/sm8150-google-flame.dtb` | for reference |
| `sources/` | the kernel and U-Boot source tarballs as built, and this repository at the built commit |
| `SOURCES.md`, `SHA256SUMS` | where everything comes from, checksums |

### Signing

`ci/setup-signing-key.sh` installs the key from the repository secrets
`ABUILD_PRIVKEY` (PEM) and `ABUILD_KEY_NAME` (e.g.
`pixel4flame-1a2b3c4d.rsa`) where pmbootstrap keeps its own key.
pmbootstrap then:
- signs the packages and the index with it;
- trusts it in its chroots;
- copies the public key into the image.

Without the secrets the build gets a throwaway key and is for testing
only: its image does not trust the key of the published repository, so
`apk update` reports that repository as untrusted.

## Reproducibility

The same commit builds the same files, apart from the signatures when the
keys differ. Checked on 2026-11-30: a CI run and a local build of the same
commit had identical packages, `u-boot.img`, kernel config and DTB. The
kernel package differed only in two causes that are fixed now (the
`vmlinux` build-id and the line order of `modules.dep`). Two local kernel
builds without ccache then gave the same `vmlinux`.

What it takes:
- **Build time.** abuild takes `SOURCE_DATE_EPOCH` from the APKBUILD's
  mtime, which pmbootstrap's copy loses. `ci/pmb.sh` writes the time of
  the repository's last commit into abuild's configuration. The kernel
  APKBUILD sets `KBUILD_BUILD_TIMESTAMP` from it and fixes the build user
  and host.
- **Python hash seed.** The msm register header generator walks a Python
  set (`drivers/gpu/drm/msm/registers/gen_header.py`), so `a6xx.xml.h`
  comes out in a random order. DWARF 5 keeps an MD5 of every source file,
  and the `vmlinux` build-id covers it. The kernel builds with
  `PYTHONHASHSEED=0`.
- **modules.dep.** depmod lists modules in directory order; the kernel
  package sorts the file.
- **No ccache for releases.** In preprocessor mode, ccache counts an
  object as a hit when only comments or `#ifdef`'d parts of a header
  changed. The object then carries the old header's MD5 in its debug
  info.

The packages are signed with RSA PKCS#1 v1.5, which is deterministic: the
same key gives the same signed files.
