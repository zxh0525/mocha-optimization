#!/usr/bin/env python3
"""Edit an ext4 image with debugfs: recursive delete + file replace. No root needed."""
import subprocess, os, sys, tempfile

IMG = sys.argv[1] if len(sys.argv) > 1 else 'work/system.img'

def dbg(args, write=False):
    cmd = ['debugfs'] + (['-w'] if write else []) + ['-R', args, IMG]
    r = subprocess.run(cmd, capture_output=True, text=True)
    return r.stdout + r.stderr

def listdir(path):
    """return list of (name, is_dir)"""
    out = dbg(f'ls -p {path}')
    res = []
    for ln in out.splitlines():
        ln = ln.strip()
        if not ln.startswith('/'): continue
        parts = ln.split('/')
        # /inode/mode/uid/gid/name/(size if file)/
        try:
            ino, mode = parts[1], parts[2]
        except IndexError:
            continue
        if len(parts) < 6: continue
        name = parts[5]
        if name in ('.', '..', ''): continue
        isdir = mode.startswith('04')
        res.append((name, isdir))
    return res

def walk_delete(path):
    """emit rm/rmdir commands for path, depth-first"""
    cmds = []
    for name, isdir in listdir(path):
        p = f'{path}/{name}'
        if isdir:
            cmds += walk_delete(p)
            cmds.append(f'rmdir {p}')
        else:
            cmds.append(f'rm {p}')
    return cmds

def delete_paths(paths):
    cmds = []
    for p in paths:
        cmds += walk_delete(p)
        cmds.append(f'rmdir {p}')
    return cmds

def run_cmds(cmds, label=''):
    if not cmds:
        return
    with tempfile.NamedTemporaryFile('w', suffix='.dbg', delete=False) as f:
        f.write('\n'.join(cmds) + '\n')
        fn = f.name
    r = subprocess.run(['debugfs', '-w', '-f', fn, IMG], capture_output=True, text=True)
    err = [l for l in (r.stdout + r.stderr).splitlines() if 'not found' in l.lower() or 'error' in l.lower() or 'Illegal' in l]
    print(f"[{label}] {len(cmds)} cmds, {len(err)} issues")
    for l in err[:10]: print("   !", l)
    os.unlink(fn)

def replace_file(dest, local, mode='0100644', uid='0', gid='0'):
    dbg(f'rm {dest}', write=True)
    dbg(f'write {local} {dest}', write=True)
    for k, v in (('mode', mode), ('uid', uid), ('gid', gid)):
        dbg(f'sif {dest} {k} {v}', write=True)
    size = dbg(f'stat {dest}')
    ok = 'not found' not in size.lower()
    print(f"[replace] {dest} <- {local} ({os.path.getsize(local)} B) {'OK' if ok else 'FAILED'}")
    return ok
