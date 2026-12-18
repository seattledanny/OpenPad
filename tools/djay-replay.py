#!/usr/bin/env python3
"""Replay a djay Pro 6 OSC capture (.tsv) to 127.0.0.1 as real OSC/UDP, at real speed.

Use it to drive MF3D without djay: close djay, set MF3D's clock to djay (or auto), then
    python3 tools/djay-replay.py                       # whole capture to port 10000
    python3 tools/djay-replay.py --from 53.8 --to 120  # a window (seconds from the first row)
    python3 tools/djay-replay.py --loop --speed 1.0

Capture rows: unix time TAB address TAB type tag TAB JSON args (from tools/osc-listen.py).
One packet per row. Before the window starts it sends the last value of every address seen
before --from ("prime"), so the app knows the loaded track, key, section etc. (--no-prime to skip).
No dependencies.
"""
import argparse, json, os, socket, struct, sys, time

DEFAULT_CAPTURE = os.environ.get("OPENPAD_DJAY_CAPTURE") or os.path.join(
    os.path.dirname(os.path.abspath(__file__)), "..", "fixtures", "djay-osc-capture.tsv")


SLEEP_MARGIN = 0.15   # only sleep for long gaps; spin close to the send time (costs one CPU core while replaying)


def osc_str(s):
    try:
        b = s.encode("latin-1")      # osc_listen.py decodes latin-1: this gives the original bytes back
    except UnicodeEncodeError:
        b = s.encode("utf-8")
    b += b"\0"
    return b + b"\0" * (-len(b) % 4)


def encode(addr, tag, args):
    out = [osc_str(addr), osc_str(tag)]
    vals = iter(args)
    for c in tag[1:]:
        if c == "f": out.append(struct.pack(">f", float(next(vals))))
        elif c == "i": out.append(struct.pack(">i", int(next(vals))))
        elif c == "d": out.append(struct.pack(">d", float(next(vals))))
        elif c == "h": out.append(struct.pack(">q", int(next(vals))))
        elif c == "s": out.append(osc_str(str(next(vals))))
        elif c in "TF": next(vals, None)            # value lives in the tag
        elif c == "N": pass
        else: raise ValueError(f"type {c!r} not supported")
    return b"".join(out)


def load(path):
    rows = []
    t0 = None
    with open(path, encoding="utf-8") as f:
        for n, line in enumerate(f, 1):
            p = line.rstrip("\n").split("\t")
            if len(p) < 4 or p[1] == "ERR":
                continue
            try:
                t = float(p[0])
                if t0 is None: t0 = t
                rows.append((t - t0, p[1], encode(p[1], p[2], json.loads(p[3]))))
            except Exception as e:
                print(f"skip line {n}: {e}", file=sys.stderr)
    return rows


def main():
    ap = argparse.ArgumentParser(description="Replay a djay OSC capture to 127.0.0.1")
    ap.add_argument("capture", nargs="?", default=DEFAULT_CAPTURE)
    ap.add_argument("--port", type=int, default=10000)
    ap.add_argument("--from", dest="t_from", type=float, default=0.0, help="start, seconds from the first row")
    ap.add_argument("--to", dest="t_to", type=float, default=None, help="end, seconds from the first row")
    ap.add_argument("--speed", type=float, default=1.0)
    ap.add_argument("--loop", action="store_true", help="repeat until Ctrl-C")
    ap.add_argument("--no-prime", action="store_true", help="don't send the state from before --from")
    a = ap.parse_args()
    if a.speed <= 0: ap.error("--speed must be > 0")

    print(f"Step 1 of 2: reading {os.path.basename(a.capture)} …", flush=True)
    rows = load(a.capture)
    if not rows:
        print("FAILED: no rows"); return 1
    end = rows[-1][0] if a.t_to is None else min(a.t_to, rows[-1][0])
    win = [r for r in rows if a.t_from <= r[0] < end] if a.t_to is not None else [r for r in rows if r[0] >= a.t_from]
    prime = {}
    if not a.no_prime:
        for t, addr, pkt in rows:
            if t >= a.t_from: break
            prime.pop(addr, None); prime[addr] = pkt        # keep order of the LAST occurrence
    print(f"        {len(rows):,} rows, {rows[-1][0]:.1f} s · window {a.t_from:.1f}-{end:.1f} s = {len(win):,} packets"
          + (f" + {len(prime)} prime" if prime else ""), flush=True)
    if not win:
        print("FAILED: empty window"); return 1

    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    dest = ("127.0.0.1", a.port)
    span = max(1e-6, end - a.t_from)
    print(f"Step 2 of 2: replaying to 127.0.0.1:{a.port} at {a.speed:g}x", flush=True)
    passes = 0
    try:
        while True:
            passes += 1
            for pkt in prime.values(): s.sendto(pkt, dest)
            start = time.monotonic()
            late = []
            next_pct = 0
            for t, addr, pkt in win:
                target = start + (t - a.t_from) / a.speed
                d = target - time.monotonic()
                if d > SLEEP_MARGIN + 0.05: time.sleep(d - SLEEP_MARGIN)
                while time.monotonic() < target: pass      # spin the rest: macOS can oversleep short sleeps by 10-80 ms
                s.sendto(pkt, dest)
                late.append(time.monotonic() - target)
                pct = int((t - a.t_from) / span * 100)
                if pct >= next_pct:
                    print(f"replaying {a.t_from:.1f}-{end:.1f} s … {pct}%" + (f" (pass {passes})" if a.loop else ""), flush=True)
                    next_pct = (pct // 10 + 1) * 10
            late.sort()
            p95 = late[int(len(late) * 0.95)] * 1000
            print(f"replaying {a.t_from:.1f}-{end:.1f} s … 100% · {len(win):,} packets · late p95 {p95:.2f} ms, max {late[-1]*1000:.2f} ms", flush=True)
            if not a.loop: break
    except KeyboardInterrupt:
        print("stopped"); return 0
    print("DONE")
    return 0


if __name__ == "__main__":
    sys.exit(main())
