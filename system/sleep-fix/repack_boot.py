#!/usr/bin/env python3
"""
重打包小米平板 1（mocha）的 Tegra boot image（"ANDROID!" 变体，page_size=2048）。

原镜像布局（已实测解析）：
    header    0x0000 - 0x07ff   ANDROID! 头，kernel_addr=0x10008000
    kernel    0x0800 - ...      zImage
    ramdisk   ...              869713 B
    second    0
    dtb       ...              95953 B  (tegra124-mocha.dtb)

用法:
    ./重打包boot.py --orig <原boot.img> --kernel <新zImage> --dtb <新.dtb> --out <新boot.img>

行为:
  * 保留原头（magic/kernel_addr/ramdisk_addr/tags_addr/page_size/os_version/name/cmdline）
  * 保留原 ramdisk 与 second 段
  * 用新 zImage 与新 dtb 替换对应段，重算 kernel_size / dt_size
  * 各段按 page_size 对齐，末尾补 0 到 4 MiB 边界（与原镜像同量级）
  * 打印新旧 SHA-256 与差异摘要

注意: bootloader 会在运行时向 cmdline 追加 tegraid/lp0_vec/pmuboard 等板级参数，
      这些来自 BCT/bootblob，不在本镜像内，改这里删不掉。
"""
import argparse
import hashlib
import struct
import sys

BOOT_MAGIC = b"ANDROID!"
HDR_FMT = "<8s11I"
HDR_SIZE = 2048


def align(n, a):
    return (n + a - 1) // a * a


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def parse_header(data):
    (magic, k_sz, k_addr, rd_sz, rd_addr, s_sz, s_addr, tags, page,
     dt_sz, unused, os_ver) = struct.unpack_from(HDR_FMT, data, 0)
    name = data[48:64].split(b"\0")[0]
    cmdline = data[64:64 + 512].split(b"\0")[0]
    return dict(magic=magic, kernel_size=k_sz, kernel_addr=k_addr,
                ramdisk_size=rd_sz, ramdisk_addr=rd_addr, second_size=s_sz,
                second_addr=s_addr, tags_addr=tags, page_size=page,
                dt_size=dt_sz, unused=unused, os_version=os_ver,
                name=name, cmdline=cmdline)


def extract_sections(img, hdr):
    """按实测布局把原镜像切成 header/kernel/ramdisk/second/dtb。"""
    page = hdr["page_size"]
    off = page
    kernel = img[off:off + hdr["kernel_size"]]
    off = align(off + hdr["kernel_size"], page)
    ramdisk = img[off:off + hdr["ramdisk_size"]]
    off = align(off + hdr["ramdisk_size"], page)
    second = img[off:off + hdr["second_size"]]
    off = align(off + hdr["second_size"], page)
    dtb = img[off:off + hdr["dt_size"]]
    return kernel, ramdisk, second, dtb


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--orig", required=True)
    ap.add_argument("--kernel", required=True, help="新的 zImage")
    ap.add_argument("--dtb", required=True, help="新的 tegra124-mocha.dtb")
    ap.add_argument("--out", required=True)
    ap.add_argument("--total-size", type=int, default=20 * 1024 * 1024,
                    help="输出镜像总字节数，默认 20 MiB（与原 LNX 分区一致）")
    args = ap.parse_args()

    img = open(args.orig, "rb").read()
    hdr = parse_header(img)
    if hdr["magic"] != BOOT_MAGIC:
        sys.exit("原镜像 magic 不是 ANDROID!，请检查")
    page = hdr["page_size"]

    old_kernel, ramdisk, second, old_dtb = extract_sections(img, hdr)
    new_kernel = open(args.kernel, "rb").read()
    new_dtb = open(args.dtb, "rb").read()

    # 原镜像 dtb 之后的剩余内容（原 bootloader 填充的尾巴）原样保留
    tail_off = align(page + len(old_kernel), page)
    tail_off = align(tail_off + len(ramdisk), page)
    tail_off = align(tail_off + len(second), page)
    tail_off += len(old_dtb)
    tail = img[tail_off:]

    hdr["kernel_size"] = len(new_kernel)
    hdr["dt_size"] = len(new_dtb)

    # 头部逐字节保留原镜像，只改 kernel_size(0x08) 与 dt_size(0x28) 两个字段。
    # 这样 cmdline / name / id / extra_cmdline 里的原始内容不会被重新填充破坏。
    out = bytearray(img[:HDR_SIZE])
    struct.pack_into("<I", out, 0x08, hdr["kernel_size"])
    struct.pack_into("<I", out, 0x28, hdr["dt_size"])

    def put(blob, align_after=True):
        nonlocal out
        out += blob
        if align_after:
            out += b"\0" * (align(len(out), page) - len(out))

    put(new_kernel)
    put(ramdisk)
    put(second)
    # dtb 在原镜像里不是页对齐的（0x6ab000 + 95953 = 0x6c26d1），尾部紧随其后，
    # 这里不能再补对齐，否则整个尾部会被推移。
    put(new_dtb, align_after=False)
    # 原镜像尾部原样保留，不足部分补 0
    out += tail
    if len(out) < args.total_size:
        out += b"\0" * (args.total_size - len(out))
    else:
        out = out[:args.total_size]

    open(args.out, "wb").write(bytes(out))

    print("原  : %s" % args.orig)
    print("      kernel=%d  ramdisk=%d  second=%d  dtb=%d  total=%d"
          % (len(old_kernel), len(ramdisk), len(second), len(old_dtb),
             len(img)))
    print("新  : %s" % args.out)
    print("      kernel=%d  ramdisk=%d  second=%d  dtb=%d  total=%d"
          % (len(new_kernel), len(ramdisk), len(second), len(new_dtb), len(out)))
    print("      cmdline 保持: %r" % hdr["cmdline"])
    print("      SHA-256 原: %s" % sha256(args.orig))
    print("      SHA-256 新: %s" % sha256(args.out))


if __name__ == "__main__":
    main()
