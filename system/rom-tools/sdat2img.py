#!/usr/bin/env python3
"""transfer.list + new.dat -> raw ext4 image (streaming, no root).
Image size = max block referenced by any command (this OTA's line[1] is NOT the
image size -- it is the tool's own new+zero accounting)."""
import sys, os

def parse(path):
    lines = open(path).read().split('\n')
    ver = int(lines[0]); declared = int(lines[1])
    cmds = []
    for ln in lines[2:]:
        ln = ln.strip()
        if not ln or ln == '0': continue
        tok, _, rest = ln.partition(' ')
        if not rest: continue
        vals = [int(x) for x in rest.split(',')]
        n = vals[0]; blocks = vals[1:1+n]
        if len(blocks) != n: raise SystemExit(f"bad: {ln[:80]}")
        cmds.append((tok, [(blocks[i], blocks[i+1]) for i in range(0, n, 2)]))
    return ver, declared, cmds

def main(lp, dp, op):
    ver, declared, cmds = parse(lp)
    total = max(e for t, rs in cmds for s, e in rs)
    size = total * 4096
    print(f"v{ver}  declared(line2)={declared}  real_total={total} blocks = {size} B = {size/2**30:.2f} GiB")
    for t in ('new','zero','erase'):
        b = sum(e-s for tt,rs in cmds if tt==t for s,e in rs)
        print(f"  {t:6} {b:8} blocks  {b*4096/2**30:.3f} GiB")
    cov = sum(e-s for tt,rs in cmds if tt in ('new','zero','erase') for s,e in rs)
    print(f"  coverage {cov} / {total}  {'FULL' if cov==total else 'GAP '+str(total-cov)}")
    nnew = sum(e-s for tt,rs in cmds if tt=='new' for s,e in rs)
    assert nnew*4096 == os.path.getsize(dp), f"new.dat mismatch {os.path.getsize(dp)} != {nnew*4096}"
    with open(dp,'rb') as fi, open(op,'wb') as fo:
        fo.truncate(size)
        for tok, rs in cmds:
            if tok not in ('zero','erase'): continue
            for s,e in rs:
                fo.seek(s*4096); fo.write(b'\0'*((e-s)*4096))
        for tok, rs in cmds:
            if tok != 'new': continue
            for s,e in rs:
                d = fi.read((e-s)*4096)
                if len(d) != (e-s)*4096: raise SystemExit(f"short read at {s}")
                fo.seek(s*4096); fo.write(d)
    print(f"OK {op} = {os.path.getsize(op)} B")

if __name__ == '__main__':
    main(*sys.argv[1:4])
