#!/usr/bin/env python3
"""从 mocha CLEAN-final.zip 还原 system.img 与 boot.img（给不想用 TWRP 的 fastboot 用户）。

用法:
    pip install brotli
    python3 tools/unpack_system_from_zip.py e-2.3-r-20261004-UNOFFICIAL-mocha-CLEAN-final.zip [输出目录]

输出:
    system.img  3,001,024,512 字节，SHA-256 3311ecba137a927f1c3c6b1fcd790f9f1bfd6cae94eee504b5a3e4a77efe8d2d
    boot.img    即 LP0 修复 boot（与 boot-LP0-fix.img 相同，SHA-256 bd531634...）
"""
import hashlib
import os
import sys
import zipfile

EXPECT_IMG_SIZE = 3001024512
EXPECT_IMG_SHA = "3311ecba137a927f1c3c6b1fcd790f9f1bfd6cae94eee504b5a3e4a77efe8d2d"
EXPECT_BOOT_SHA = "bd5316340def8c84cc820cca31dc1f0f400d3c025358519c773a26cec828a734"
TOTAL_BLOCKS = 732672
BLOCK = 4096


def parse_transfer_list(text):
    lines = text.splitlines()
    if len(lines) < 5 or lines[0] != "4":
        raise SystemExit("不支持的 system.transfer.list 版本（期望 v4）")
    declared = int(lines[1])
    if declared != TOTAL_BLOCKS:
        raise SystemExit("块数不符: %s" % declared)
    expect = 0
    for line in lines[4:]:
        line = line.strip()
        if not line:
            continue
        parts = line.split()
        cmd = parts[0]
        nums = [int(x) for x in ",".join(parts[1:]).split(",") if x != ""]
        if cmd == "new":
            count = nums[0]
            vals = nums[1:]
            if count != len(vals) or count % 2:
                raise SystemExit("transfer list 格式异常: " + line)
            for i in range(0, len(vals), 2):
                s, e = vals[i], vals[i + 1]
                if s != expect or e <= s:
                    raise SystemExit("transfer list 不是连续顺序覆盖: 期望起点 %d，得到 %d-%d" % (expect, s, e))
                expect = e
        elif cmd in ("zero", "erase"):
            raise SystemExit("此脚本只处理全量 new 的 transfer list（本发布包即如此）")
        else:
            raise SystemExit("未知命令: " + line)
    if expect != TOTAL_BLOCKS:
        raise SystemExit("transfer list 未覆盖全部块: %d/%d" % (expect, TOTAL_BLOCKS))


def main():
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    zp = sys.argv[1]
    outdir = sys.argv[2] if len(sys.argv) > 2 else "."
    os.makedirs(outdir, exist_ok=True)
    try:
        import brotli
    except ImportError:
        raise SystemExit("缺少 brotli 模块：请先执行  pip install brotli")

    with zipfile.ZipFile(zp) as z:
        names = set(z.namelist())
        for need in ("system.new.dat.br", "system.transfer.list", "boot.img"):
            if need not in names:
                raise SystemExit("zip 里缺少 " + need + "，这不是 CLEAN-final.zip？")
        parse_transfer_list(z.read("system.transfer.list").decode())

        boot = z.read("boot.img")
        boot_sha = hashlib.sha256(boot).hexdigest()
        if boot_sha != EXPECT_BOOT_SHA:
            raise SystemExit("zip 内 boot.img 哈希不符: " + boot_sha)
        with open(os.path.join(outdir, "boot.img"), "wb") as f:
            f.write(boot)
        print("boot.img  OK  %d B  sha256=%s" % (len(boot), boot_sha))

        out_img = os.path.join(outdir, "system.img")
        h = hashlib.sha256()
        n = 0
        d = brotli.Decompressor()
        with z.open("system.new.dat.br") as fi, open(out_img, "wb") as fo:
            while True:
                b = fi.read(2 * 1024 * 1024)
                if not b:
                    break
                out = d.process(b)
                if out:
                    fo.write(out)
                    h.update(out)
                    n += len(out)
                if n % (256 * 1024 * 1024) < 2 * 1024 * 1024:
                    print("  ... %d MiB" % (n // (1024 * 1024)), flush=True)
        if n != EXPECT_IMG_SIZE:
            raise SystemExit("system.img 大小不符: %d" % n)
        if h.hexdigest() != EXPECT_IMG_SHA:
            raise SystemExit("system.img 哈希不符: " + h.hexdigest())
        print("system.img OK  %d B  sha256=%s" % (n, h.hexdigest()))
    print("\n完成。fastboot 刷写（mocha 分区名: LNX=boot, APP=system）:")
    print("  adb reboot bootloader")
    print("  fastboot flash LNX %s/boot.img" % outdir)
    print("  fastboot flash APP %s/system.img" % outdir)
    print("  fastboot reboot")


if __name__ == "__main__":
    main()
