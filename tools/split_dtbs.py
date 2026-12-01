#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# Extract FDT blobs from an Android boot.img (v2) and dtbo.img into out_dir as .dtb and .dts
import struct, sys, os
import fdt
boot, dtbo, out = sys.argv[1], sys.argv[2], sys.argv[3]
os.makedirs(out, exist_ok=True)

def fdts_in(buf):
    res, i = [], 0
    while True:
        i = buf.find(b'\xd0\x0d\xfe\xed', i)
        if i < 0: return res
        size = struct.unpack('>I', buf[i+4:i+8])[0]
        if 0x100 < size < 0x400000 and i + size <= len(buf):
            res.append(buf[i:i+size]); i += size
        else:
            i += 4

b = open(boot, 'rb').read()
ksz, kaddr, rsz, raddr, ssz, saddr, tags, page, hv = struct.unpack('<9I', b[8:44])
print(f'boot.img: header_version={hv} page={page} kernel={ksz} ramdisk={rsz}')
cmdline = b[64:64+512].split(b'\0')[0].decode(errors='replace')
print('cmdline:', cmdline)
kernel = b[page:page+ksz]
blobs = [('boot', x) for x in fdts_in(kernel)]
d = open(dtbo, 'rb').read()
magic, total, hsz, esz, cnt, off, pg, ver = struct.unpack('>8I', d[:32])
print(f'dtbo.img: magic={magic:#x} entries={cnt}')
for n in range(cnt):
    e = d[off + n*esz: off + (n+1)*esz]
    sz, o, id_, rev = struct.unpack('>4I', e[:16])
    blobs.append((f'dtbo{n}_id{id_:#x}_rev{rev:#x}', d[o:o+sz]))
for name, blob in blobs:
    t = fdt.parse_dtb(blob)
    root = t.get_node('/')
    model = root.get_property('model').value if root.exist_property('model') else '?'
    bid = root.get_property('qcom,board-id').data if root.exist_property('qcom,board-id') else None
    tag = f'{name}'
    open(f'{out}/{tag}.dtb', 'wb').write(blob)
    open(f'{out}/{tag}.dts', 'w', encoding='utf-8').write(t.to_dts())
    print(f'{tag}: size={len(blob)} model={model!r} board-id={bid}')
