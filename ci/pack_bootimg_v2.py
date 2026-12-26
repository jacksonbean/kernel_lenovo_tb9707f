#!/usr/bin/env python3
import hashlib
import struct
import sys


def align(n, page):
    return (n + page - 1) & ~(page - 1)


def main():
    stock_path, kernel_path, ramdisk_path, dtb_path, out_path = sys.argv[1:6]
    stock = open(stock_path, 'rb').read()
    kernel = open(kernel_path, 'rb').read()
    ramdisk = open(ramdisk_path, 'rb').read()
    dtb = open(dtb_path, 'rb').read()

    assert stock[:8] == b'ANDROID!', 'bad magic'
    hdr = bytearray(stock[:4096])
    (k_size, k_addr, r_size, r_addr, s_size, s_addr, tags_addr, page_size, hdr_ver,
     os_ver) = struct.unpack_from('<10I', hdr, 8)
    assert hdr_ver == 2, f'expected header v2, got {hdr_ver}'
    assert page_size == 4096, f'expected page 4096, got {page_size}'

    stock_dtb_pos = stock.find(dtb[:4096])
    s_k_pos = page_size
    s_r_pos = align(s_k_pos + k_size, page_size)
    rec_dtbo_size, = struct.unpack_from('<I', hdr, 1200)
    dtb_size_field, = struct.unpack_from('<I', hdr, 1216)

    print(f'stock: k_size={k_size} r_size={r_size} s_size={s_size} rec_dtbo={rec_dtbo_size} dtb_pos={stock_dtb_pos}')

    k_pos = page_size
    r_pos = align(k_pos + len(kernel), page_size)
    s_pos = align(r_pos + len(ramdisk), page_size)

    assert s_size == 0 and rec_dtbo_size == 0, f'nonzero second/rec_dtbo: {s_size}/{rec_dtbo_size}'
    assert stock_dtb_pos == s_pos, f'stock dtb pos {stock_dtb_pos} != expected {s_pos}'
    assert dtb_size_field == len(dtb), f'dtb size mismatch {dtb_size_field} vs {len(dtb)}'
    dtb_new_pos = s_pos
    struct.pack_into('<Q', hdr, 1204, 0)

    print(f'new: k_pos={k_pos} r_pos={r_pos} dtb_pos={dtb_new_pos}')

    struct.pack_into('<I', hdr, 8, len(kernel))
    struct.pack_into('<I', hdr, 16, len(ramdisk))
    struct.pack_into('<I', hdr, 1216, len(dtb))

    sha = hashlib.sha1()
    for blob in (kernel, ramdisk, b'', dtb):
        sha.update(blob)
        sha.update(struct.pack('<I', len(blob)))
    hdr[144:176] = sha.digest() + b'\x00' * 12

    total = align(dtb_new_pos + len(dtb), page_size)
    out = bytearray(total)
    out[:len(hdr)] = hdr
    out[k_pos:k_pos + len(kernel)] = kernel
    out[r_pos:r_pos + len(ramdisk)] = ramdisk
    out[dtb_new_pos:dtb_new_pos + len(dtb)] = dtb
    open(out_path, 'wb').write(out)
    print(f'wrote {out_path}: {len(out)} bytes (limit 100663296)')


if __name__ == '__main__':
    main()
