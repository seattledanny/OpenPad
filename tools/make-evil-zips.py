#!/usr/bin/env python3
"""Hand-made bad .openpad files for `openpad-test h` (OPENPAD_H_EVIL=<dir>). Each must be refused before unpacking.
Usage: python3 tools/make-evil-zips.py OUTDIR"""
import os, stat, sys, zipfile
out = sys.argv[1]; os.makedirs(out, exist_ok=True)
M = '{"format":"openpad","kind":"mapping","item":"mapping.json"}'
MAP = '{"kind":"mapping","name":"x","device":"mf3d"}'
def z(name, entries):
    with zipfile.ZipFile(os.path.join(out, name), "w") as zf:
        for n, data, mode in entries:
            zi = zipfile.ZipInfo(n); zi.create_system = 3
            zi.external_attr = (mode or (stat.S_IFREG | 0o644)) << 16
            zf.writestr(zi, data)
z("dotdot.openpad", [("manifest.json", M, 0), ("mapping.json", MAP, 0), ("../escape.txt", "x", 0)])
z("absolute.openpad", [("manifest.json", M, 0), ("mapping.json", MAP, 0), ("/tmp/abs.txt", "x", 0)])
z("symlink.openpad", [("manifest.json", M, 0), ("mapping.json", MAP, 0), ("sounds", "/etc", stat.S_IFLNK | 0o777)])
z("bomb.openpad", [("manifest.json", M, 0), ("mapping.json", MAP, 0), ("big.bin", b"\0" * (1_300_000_000 // 1), 0)]) if os.environ.get("OPENPAD_EVIL_BOMB") else None
print("wrote", sorted(os.listdir(out)))
