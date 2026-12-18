#!/usr/bin/env python3
"""Placeholder sounds. Synth only, stdlib. Swap in real samples any time.
Writes Resources/samples/*.wav (44.1 kHz stereo 16-bit). loop-drums.wav = 4 bars at 120 BPM.
Usage: make_placeholders.py [file.wav ...]   (only those files; default = all)"""
import math, random, struct, wave, os, sys
SR = 44100
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Resources", "samples")
os.makedirs(OUT, exist_ok=True)
random.seed(7)
ONLY = set(sys.argv[1:])

def write(name, mono):
    if ONLY and name not in ONLY: return
    peak = max(1e-9, max(abs(x) for x in mono)); g = 0.85 / peak
    with wave.open(os.path.join(OUT, name), "wb") as w:
        w.setnchannels(2); w.setsampwidth(2); w.setframerate(SR)
        w.writeframes(b"".join(struct.pack("<hh", v, v) for v in (int(max(-1, min(1, x * g)) * 32767) for x in mono)))

def env(n, a=0.005, r=None):
    a = int(a * SR); r = n if r is None else int(r * SR)
    return [min(1, i / max(1, a)) * math.exp(-i / max(1, r) * 5) for i in range(n)]

def tone(sec, f0, f1=None, kind="saw", a=0.005, r=None, noise=0.0):
    n = int(sec * SR); f1 = f0 if f1 is None else f1; ph = 0; e = env(n, a, r if r else sec); out = []
    for i in range(n):
        f = f0 * (f1 / f0) ** (i / n); ph += f / SR
        s = {"saw": 2 * (ph % 1) - 1, "sin": math.sin(2 * math.pi * ph), "sq": 1 if ph % 1 < .5 else -1}[kind]
        out.append((s * (1 - noise) + random.uniform(-1, 1) * noise) * e[i])
    return out

def mix(*xs):
    n = max(len(x) for x in xs); return [sum(x[i] for x in xs if i < len(x)) for i in range(n)]

S = {
 "airhorn.wav": mix(tone(1.8, 466, kind="saw", r=6), tone(1.8, 470, kind="saw", r=6), tone(1.8, 233, kind="sq", r=6)),
 "rewind.wav": tone(1.2, 1800, 120, kind="saw", r=3, noise=.2),
 "crowd.wav": tone(3.4, 300, 300, kind="sin", a=.4, r=2, noise=.95),
 "siren.wav": [math.sin(2*math.pi*(700+300*math.sin(2*math.pi*2*i/SR))*i/SR)*0.8 for i in range(int(2.6*SR))],
 "laser.wav": tone(.6, 3000, 200, kind="sq", r=.5),
 "scratch.wav": tone(.9, 400, 900, kind="saw", r=.6, noise=.5),
 "impact.wav": mix(tone(2.1, 120, 35, kind="sin", r=2.5), tone(.4, 100, 100, kind="sin", r=.2, noise=1)),
 "bell.wav": mix(tone(1.5, 880, kind="sin", r=1.5), tone(1.5, 2217, kind="sin", r=.8)),
 "noise.wav": tone(1.4, 200, 200, kind="sin", a=.05, r=1, noise=.9),
 "clap.wav": tone(.4, 1000, 1000, kind="sin", r=.12, noise=1),
 "riser.wav": tone(4.0, 200, 2400, kind="saw", a=3.5, r=40, noise=.4),
 "count.wav": [x for k in range(4) for x in (tone(.12, 1000 if k < 3 else 1500, kind="sin", r=.3) + [0]*int(.38*SR))],
 "whoosh.wav": tone(1.0, 300, 300, kind="sin", a=.5, r=.6, noise=1),
 "kick.wav": tone(.3, 150, 45, kind="sin", r=.35),
 "sub.wav": tone(2.4, 90, 30, kind="sin", r=3),
 "shot.wav": mix(tone(.7, 80, 40, kind="sin", r=.4), tone(.25, 300, 300, kind="sin", r=.1, noise=1)),
}
for k, v in S.items(): write(k, v)

# 4-bar drum loop at 120 BPM: kick 1+3, snare 2+4, hats 8ths. Exactly 8.000 s.
beat = SR // 2; n = 16 * beat; loop = [0.0] * n
kick, snare, hat = tone(.3, 150, 45, "sin", r=.35), tone(.2, 200, 180, "sin", r=.1, noise=.8), tone(.05, 1, 1, "sin", r=.03, noise=1)
def put(s, at, g):
    for i, x in enumerate(s):
        if at + i < n: loop[at + i] += x * g
for b in range(16):
    put(kick if b % 2 == 0 else snare, b * beat, 1 if b % 2 == 0 else .7)
    put(hat, b * beat, .25); put(hat, b * beat + beat // 2, .2)
write("loop-drums.wav", loop)

# 4-bar bass loop + 4-bar keys loop at 120 BPM (8.000 s each) so the Now strip reads drums / bass / keys.
def bar_loop(notes, make, g):
    out = [0.0] * n
    for k, f in enumerate(notes):
        s = make(f)
        for i, x in enumerate(s):
            if k * beat + i < n: out[k * beat + i] += x * g
    return out
roots = [55, 55, 73.4, 65.4] * 4          # A A D C, one per beat
write("loop-bass.wav", bar_loop(roots, lambda f: tone(.42, f, f, "saw", r=.25), .55))
# Keys (v0.3 re-make): a 4-bar phrase you can hear. One chord per bar, Am | F | C | G, stabs on every beat,
# beat 1 of each bar accented with the bass note, a soft kick on beat 1 of bar 1 only (the "top" of the loop).
def chord(freqs, sec, g):
    return [x * g for x in mix(*[tone(sec, f, f, "sin", r=sec * .9) for f in freqs])]
prog = [(110.0, [220.0, 261.6, 329.6]),    # Am
        (87.3,  [174.6, 220.0, 261.6]),    # F
        (130.8, [261.6, 329.6, 392.0]),    # C
        (98.0,  [196.0, 246.9, 293.7])]    # G
keys = [0.0] * n
def put_k(s, at, g):
    for i, x in enumerate(s):
        if at + i < n: keys[at + i] += x * g
for bar, (root, tri) in enumerate(prog):
    for b in range(4):
        at = (bar * 4 + b) * beat
        put_k(chord(tri, .38, 1), at, 1.0 if b == 0 else .45)
        if b == 0: put_k(tone(.9, root, root, "sin", r=.8), at, .8)
    if bar == 0: put_k(kick, 0, .9)
write("loop-keys.wav", keys)
print("wrote", ", ".join(sorted(ONLY)) if ONLY else f"{len(S) + 3} files", "to", os.path.normpath(OUT))
