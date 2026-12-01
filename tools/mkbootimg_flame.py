#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build an Android boot image that the stock Pixel 4 ABL boots directly,
without U-Boot and systemd-boot.

Header v2 (default) is the stock Pixel 4 layout: kernel, ramdisk, then the
DTB in its own section (dtb_addr 0x1f00000). Header v0 appends the DTB to
the kernel instead; the Pixel 4 ABL rejected a v0 image with a ramdisk
("Error verifying the received boot.img: Invalid Parameter", 2026-11-21),
although it boots v0 images without one (U-Boot).

Offsets as in the stock boot.img and in pmaports for Qualcomm ABL devices:
page size 4096, base 0, kernel 0x8000, ramdisk 0x1000000, tags 0x100,
dtb 0x1f00000. The id field is the SHA-1 that AOSP mkbootimg computes.

Usage: python3 -I mkbootimg_flame.py --kernel vmlinuz --dtb flame.dtb \
         --ramdisk initramfs --cmdline "..." [--header-version 0|2] -o boot.img
"""
import argparse
import hashlib
import struct

PAGE = 4096
BASE = 0x00000000
KERNEL_OFFSET = 0x00008000
RAMDISK_OFFSET = 0x01000000
TAGS_OFFSET = 0x00000100
DTB_OFFSET = 0x01f00000
HEADER_V2_SIZE = 1660


def pad(data: bytes) -> bytes:
    return data + b"\0" * ((-len(data)) % PAGE)


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--kernel", required=True, help="gzip'd arm64 Image")
    ap.add_argument("--dtb", required=True)
    ap.add_argument("--ramdisk", required=True)
    ap.add_argument("--cmdline", default="")
    ap.add_argument("--header-version", type=int, choices=(0, 2), default=2)
    ap.add_argument("--os-version", type=lambda s: int(s, 0), default=0,
                    help="os_version field (stock TP1A.221005.002.B2: 0x1a00016a)")
    ap.add_argument("-o", "--output", required=True)
    args = ap.parse_args()

    kernel = open(args.kernel, "rb").read()
    dtb = open(args.dtb, "rb").read()
    ramdisk = open(args.ramdisk, "rb").read()
    cmdline = args.cmdline.encode()
    if len(cmdline) >= 512:
        raise SystemExit("cmdline longer than 511 bytes")
    v2 = args.header_version == 2
    if not v2:
        kernel += dtb

    sha = hashlib.sha1()
    blobs = [kernel, ramdisk, b""]           # second stage is empty
    if v2:
        blobs += [b"", dtb]                  # recovery dtbo, dtb
    for blob in blobs:
        sha.update(blob)
        sha.update(struct.pack("<I", len(blob)))

    header = struct.pack(
        "<8s10I16s512s32s1024s",
        b"ANDROID!",
        len(kernel), BASE + KERNEL_OFFSET,
        len(ramdisk), BASE + RAMDISK_OFFSET,
        0, 0,                       # second stage
        BASE + TAGS_OFFSET,
        PAGE,
        args.header_version,
        args.os_version,            # os version / patch level
        b"",                        # board name
        cmdline,
        sha.digest(),
        b"",                        # extra cmdline
    )
    if v2:
        header += struct.pack("<IQI", 0, 0, HEADER_V2_SIZE)     # recovery dtbo, header size
        header += struct.pack("<IQ", len(dtb), BASE + DTB_OFFSET)
        assert len(header) == HEADER_V2_SIZE, len(header)

    with open(args.output, "wb") as out:
        out.write(pad(header))
        out.write(pad(kernel))
        out.write(pad(ramdisk))
        if v2:
            out.write(pad(dtb))
    print(f"{args.output}: header v{args.header_version}, kernel {len(kernel)} B, "
          f"ramdisk {len(ramdisk)} B, dtb {len(dtb)} B, cmdline {len(cmdline)} B")


if __name__ == "__main__":
    main()
