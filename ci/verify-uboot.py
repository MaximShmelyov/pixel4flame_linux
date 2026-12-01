#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Sanity-check the U-Boot Android boot image for google-flame.

Checks: boot image v0 header with 4096-byte pages, gzip'd U-Boot followed by
the flame DTB in the kernel slot, and the userdata blkmap preboot in the
embedded default environment.
Usage: python3 -I verify-uboot.py <u-boot.img>
"""
import struct
import sys
import zlib

data = open(sys.argv[1], "rb").read()
fail = False


def check(ok: bool, what: str) -> None:
    global fail
    print(("OK   " if ok else "FAIL ") + what)
    fail |= not ok


check(data[:8] == b"ANDROID!", "Android boot image magic")
kernel_size, = struct.unpack_from("<I", data, 8)
page_size, header_version = struct.unpack_from("<II", data, 36)
check(page_size == 4096, f"page size {page_size}")
check(header_version == 0, f"header version {header_version}")

kernel = data[page_size:page_size + kernel_size]
d = zlib.decompressobj(16 + zlib.MAX_WBITS)
uboot = d.decompress(kernel)
dtb = d.unused_data
check(len(uboot) > 100_000, f"gzip'd U-Boot payload ({len(uboot)} bytes)")
check(dtb[:4] == b"\xd0\x0d\xfe\xed", f"DTB appended after U-Boot ({len(dtb)} bytes)")
check(b"google,floral-sm8150" in dtb or b"Google Pixel 4" in dtb, "DTB is google-flame")
check(b"blkmap create root" in uboot and b"part start scsi 0 userdata" in uboot,
      "default env maps userdata via blkmap")

sys.exit(1 if fail else 0)
