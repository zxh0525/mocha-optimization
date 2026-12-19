#!/usr/bin/env python3
"""Apply the CLEAN image edits: recursive deletes + file injection with
exact mode/uid/gid and security.selinux xattr (debugfs, no root needed).

Usage:
  apply-clean.py del  /system/product/app/Browser ...
  apply-clean.py put  <local> <dest> [mode] [uid] [gid] [selinux]
"""
import os
import subprocess
import sys
import tempfile

ROM = os.path.dirname(os.path.abspath(__file__))
IMG = os.path.join(ROM, 'work', 'system.img')

DEF_SELINUX = 'u:object_r:system_file:s0'


def dbg(args, write=False):
    cmd = ['debugfs'] + (['-w'] if write else []) + ['-R', args, IMG]
    r = subprocess.run(cmd, capture_output=True, text=True)
    return r.stdout + r.stderr


def listdir(path):
    out = dbg(f'ls -p {path}')
    res = []
    for ln in out.splitlines():
        ln = ln.strip()
        if not ln.startswith('/'):
            continue
        parts = ln.split('/')
        if len(parts) < 6:
            continue
        name, mode = parts[5], parts[2]
        if name in ('.', '..', ''):
            continue
        res.append((name, mode.startswith('04')))
    return res


def walk_delete(path):
    cmds = []
    for name, isdir in listdir(path):
        p = f'{path}/{name}'
        if isdir:
            cmds += walk_delete(p)
            cmds.append(f'rmdir {p}')
        else:
            cmds.append(f'rm {p}')
    cmds.append(f'rmdir {path}')
    return cmds


def run_cmds(cmds, label=''):
    if not cmds:
        print(f'[{label}] nothing to do')
        return 0
    with tempfile.NamedTemporaryFile('w', suffix='.dbg', delete=False) as f:
        f.write('\n'.join(cmds) + '\n')
        fn = f.name
    r = subprocess.run(['debugfs', '-w', '-f', fn, IMG], capture_output=True, text=True)
    out = r.stdout + r.stderr
    bad = [l for l in out.splitlines()
           if 'not found' in l.lower() or 'error' in l.lower() or 'illegal' in l.lower()]
    print(f'[{label}] {len(cmds)} cmds, {len(bad)} issues')
    for l in bad[:10]:
        print('   !', l)
    os.unlink(fn)
    return len(bad)


def put(local, dest, mode='0100644', uid='0', gid='0', selinux=DEF_SELINUX):
    dbg(f'rm {dest}', write=True)
    dbg(f'write {local} {dest}', write=True)
    dbg(f'sif {dest} mode {mode}', write=True)
    dbg(f'sif {dest} uid {uid}', write=True)
    dbg(f'sif {dest} gid {gid}', write=True)
    # drop any stale xattr then set the correct label.
    # debugfs ea_set takes the value bytes from a file: NUL-terminated label.
    dbg(f'ea_rm {dest} security.selinux', write=True)
    with tempfile.NamedTemporaryFile('wb', suffix='.sel', delete=False) as xf:
        xf.write(selinux.encode() + b'\0')
        xfn = xf.name
    dbg(f'ea_set {dest} security.selinux -f {xfn}', write=True)
    os.unlink(xfn)
    chk = dbg(f'ea_list {dest}')
    ok = selinux in chk
    st = dbg(f'stat {dest}')
    exists = 'File not found' not in st
    print(f'[put] {dest} <- {os.path.basename(local)} ({os.path.getsize(local)} B) '
          f'exists={exists} selinux_ok={ok}')
    return exists and ok


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 1
    act = sys.argv[1]
    if act == 'del':
        cmds = []
        for p in sys.argv[2:]:
            cmds += walk_delete(p)
        return 0 if run_cmds(cmds, 'delete') == 0 else 1
    if act == 'put':
        local, dest = sys.argv[2], sys.argv[3]
        rest = sys.argv[4:]
        mode = rest[0] if len(rest) > 0 else '0100644'
        uid = rest[1] if len(rest) > 1 else '0'
        gid = rest[2] if len(rest) > 2 else '0'
        selinux = rest[3] if len(rest) > 3 else DEF_SELINUX
        return 0 if put(local, dest, mode, uid, gid, selinux) else 1
    print(__doc__)
    return 1


if __name__ == '__main__':
    sys.exit(main())
