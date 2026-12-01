#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Read-only checks of the exported google-flame.img (no mounting).

Checks the GPT (4096-byte sectors for UFS, two partitions) and, via debugfs
on the ext4 root partition, what each kind of image must and must not carry:
- both: the flame tools; no machine-id, no SSH host keys and no resolv.conf
  of the build host (every device makes its own identity on first boot);
- generic: no SSH key, password login over USB only, the initial password
  marked as expired;
- personal: at least one SSH key for the user.
Usage: python3 -I verify-image.py <google-flame.img> <user> <generic|personal>
Env (optional): FLAME_APK_REPO_LINE, a line /etc/apk/repositories must
have; FLAME_KERNEL_PIN, a line /etc/apk/world must have.
"""
import os
import struct
import subprocess
import sys

img, user, kind = sys.argv[1], sys.argv[2], sys.argv[3]
if kind not in ("generic", "personal"):
    sys.exit("kind must be generic or personal")
fail = False


def check(ok: bool, what: str) -> None:
    global fail
    print(("OK   " if ok else "FAIL ") + what)
    fail |= not ok


parts = []
with open(img, "rb") as f:
    for sector in (4096, 512):
        f.seek(sector)
        hdr = f.read(92)
        if hdr[:8] == b"EFI PART":
            break
    else:
        sector = 0
    check(sector == 4096, f"GPT with 4096-byte sectors (found {sector or 'none'})")
    if sector:
        lba, count, size = struct.unpack_from("<QII", hdr, 72)
        f.seek(lba * sector)
        table = f.read(count * size)
        for i in range(count):
            entry = table[i * size:(i + 1) * size]
            if entry[:16] == b"\0" * 16:
                continue
            first, last = struct.unpack_from("<QQ", entry, 32)
            parts.append((first * sector, (last - first + 1) * sector))

check(len(parts) == 2, f"two partitions (boot, root), found {len(parts)}")
if len(parts) != 2:
    sys.exit(1)
fs = f"{img}?offset={parts[1][0]}"


def debugfs(cmd: str) -> str:
    return subprocess.run(["/usr/sbin/debugfs", "-R", cmd, fs],
                          capture_output=True, text=True).stdout


def exists(path: str) -> bool:
    return "Inode:" in debugfs(f"stat {path}")


home = next((l.split(":")[5] for l in debugfs("cat /etc/passwd").splitlines()
             if l.split(":")[0] == user), None)
check(home is not None, f"user {user} exists")
keys = debugfs(f"cat {home}/.ssh/authorized_keys") if home else ""
nkeys = len([l for l in keys.splitlines() if l.startswith(("ssh-", "ecdsa-", "sk-"))])

check(exists("/usr/sbin/flame-setup"), "flame-setup installed")
check(exists("/usr/sbin/flame-boot"), "flame-boot installed")
check(not exists("/etc/machine-id"), "no machine-id")
host_keys = [l for l in debugfs("ls -l /etc/ssh").split() if l.startswith("ssh_host_")]
check(not host_keys, f"no SSH host keys ({len(host_keys)} found)")
check(not exists("/etc/resolv.conf.flame-orig"), "no resolv.conf of the build host")

# From ci/build-image.sh: the project's apk repository and the kernel pin
repo_line = os.environ.get("FLAME_APK_REPO_LINE")
if repo_line:
    repos = debugfs("cat /etc/apk/repositories").splitlines()
    check(repo_line in repos, f"apk repository {repo_line}")
pin = os.environ.get("FLAME_KERNEL_PIN")
if pin:
    world = debugfs("cat /etc/apk/world").splitlines()
    check(pin in world, f"kernel pinned in /etc/apk/world ({pin})")

if kind == "personal":
    check(nkeys > 0, f"{home}/.ssh/authorized_keys has {nkeys} key(s)")
else:
    check(nkeys == 0, f"no SSH key ({nkeys} found)")
    check(exists("/etc/ssh/sshd_config.d/90-flame-usb-password.conf"),
          "password login over USB enabled")
    shadow = next((l.split(":") for l in debugfs("cat /etc/shadow").splitlines()
                   if l.split(":")[0] == user), None)
    check(shadow is not None and shadow[2] == "0",
          "initial password must be changed at the first login")

sys.exit(1 if fail else 0)
