#!/usr/bin/env python3
"""OpenPad test fixtures. Builds a fake "OpenPad Sounds" library with v1 tags (the older tag layout
the app still reads) + a v1 _tags.json, plus untagged/ files for auto-tag tests. Speech = macOS `say`.

Run:  python3 tools/make-fixtures.py [OUT]   (pip install mutagen first, e.g. in a venv)
Default OUT = <repo>/fixtures/OpenPad Sounds  (gitignored; wiped and rebuilt each run; only that folder).
Needs: mutagen (venv), /usr/bin/say + afconvert (macOS), ffmpeg with libmp3lame (homebrew).
"""
import json, math, os, random, re, shutil, struct, subprocess, sys, tempfile, wave
from mutagen.wave import WAVE
from mutagen.id3 import ID3, TIT2, TPE1, TALB, TCON, COMM, GRP1, TIT1, TPUB, TXXX, TBPM, TKEY, GEOB

OUT = os.path.abspath(os.path.expanduser(sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "fixtures", "OpenPad Sounds")))
if os.path.basename(OUT) != "OpenPad Sounds" or "fixtures" not in OUT:
    sys.exit("refusing: OUT must be a .../fixtures/.../OpenPad Sounds folder")

# ── names + tag rules ──
GAMES = {
 "Steel Fist": ("Steel Fist", "Pixel Works", ["fighting game", "arcade", "90s"]),
 "Shadow Klash": ("Shadow Klash", "Neon Forge", ["fighting game", "arcade", "90s"]),
 "Combo King": ("Combo King", "Blue Comet", ["fighting game", "arcade", "90s"]),
 "Jump Hero": ("Jump Hero", "Tiny Planet", ["cart", "8-bit", "retro"]),
 "Crystal Quest": ("Crystal Quest", "Tiny Planet", ["retro"]),
 "Turbo Fox": ("Turbo Fox", "Bolt Games", ["console", "16-bit", "retro"]),
 "Maze Muncher": ("Maze Muncher", "Dot Arcade", ["arcade", "8-bit", "retro", "80s"]),
 "Hoop Slam": ("Hoop Slam", "Neon Forge", ["arcade", "sports", "basketball", "90s"]),
 "Star Saga": ("Star Saga", "Moon Crest", ["rpg", "jingle"]),
 "Orbit Strike": ("Orbit Strike", "Ring Labs", ["fps", "announcer", "2000s"]),
 "Arena Rush": ("Arena Rush", "Bright Peak", ["fps", "announcer", "2000s"]),
}
VG = {
 "Perfect": ("Steel Fist", ["announcer", "win"], "Perfect!"),
 "Flame Wave": ("Steel Fist", ["move", "fireball", "taro"], "Flame wave!"),
 "KO": ("Steel Fist", ["announcer", "knockout", "win"], "K.O.!"),
 "Round 1 Fight": ("Steel Fist", ["announcer", "start", "countdown"], "Round 1... Fight!"),
 "Come Back Here": ("Shadow Klash", ["ninja", "catchphrase"], "Come back here!"),
 "Finish Them": ("Shadow Klash", ["announcer", "warlord", "catchphrase"], "Finish them!"),
 "Final Blow": ("Shadow Klash", ["music", "sting", "win"], "Final Blow theme"),
 "Crispy": ("Shadow Klash", ["easter egg", "comedy", "catchphrase"], "Crispy!"),
 "Chain Breaker": ("Combo King", ["announcer"], "Chain breaker!"),
 "Its Go Time": ("Jump Hero", ["voice", "catchphrase", "3d era"], "It's go time!"),
 "Hero Coin": ("Jump Hero", ["coin", "money", "chime", "win"], ""),
 "Hero Extra Life": ("Jump Hero", ["1up", "extra life", "win"], ""),
 "Hero Power Up": ("Jump Hero", ["potion", "power up", "level up"], ""),
 "Hero Game Over": ("Jump Hero", ["game over", "lose", "fail", "jingle"], ""),
 "Hero Level Clear": ("Jump Hero", ["level complete", "win", "jingle", "victory"], ""),
 "Quest Item Found": ("Crystal Quest", ["chest", "item", "win", "reveal", "jingle"], ""),
 "Quest Secret": ("Crystal Quest", ["secret", "puzzle", "reveal", "chime"], ""),
 "Fox Ring": ("Turbo Fox", ["ring", "coin", "chime"], ""),
 "Muncher Lose": ("Maze Muncher", ["lose", "fail", "game over"], ""),
 "Slam Time": ("Hoop Slam", ["announcer", "dunk", "catchphrase", "hype"], "Slam time!"),
 "Hes Unstoppable": ("Hoop Slam", ["announcer", "catchphrase", "hype"], "He's unstoppable!"),
 "Saga Victory": ("Star Saga", ["victory", "fanfare", "win"], ""),
 "Headshot": ("Arena Rush", ["announcer"], "Headshot!"),
 "Two Down": ("Orbit Strike", ["announcer", "multikill"], "Two down!"),
 "Three Down": ("Orbit Strike", ["announcer", "multikill"], "Three down!"),
}
OTHER = {
 "Air Horn": ("sfx", ["air horn", "horn", "hype", "dj classic"], ["hype", "drop"]),
 "Are You Ready": ("vocal", ["vocal", "shout", "hype"], ["hype", "intro"]),
 "Bomb Drop": ("sfx", ["boom", "explosion", "impact", "drop"], ["drop", "transition"]),
 "Dancehall Siren": ("sfx", ["siren", "dancehall", "reggae", "dj classic"], ["hype"]),
 "Downlifter": ("sfx", ["downlifter", "sweep", "fx"], ["transition"]),
 "Reggae Gunshot": ("sfx", ["gunshot", "dancehall", "reggae", "dj classic"], ["hype"]),
 "Rewind Pull Up": ("sfx", ["rewind", "pull up", "wheel up", "dancehall", "dj classic"], ["transition", "hype"]),
 "Riser": ("sfx", ["riser", "build up", "sweep", "edm", "fx"], ["build", "transition"]),
 "Vinyl Stop": ("sfx", ["vinyl stop", "record stop", "brake", "turntable"], ["transition", "comedy"]),
 "Applause Big": ("crowd", ["applause", "clapping", "cheer", "big crowd"], ["karaoke", "raffle", "award"]),
 "Applause Small Room": ("crowd", ["applause", "clapping", "small crowd"], ["karaoke", "toast", "award"]),
 "Crowd Aww": ("crowd", ["aww", "sympathy", "reaction"], ["karaoke", "comedy"]),
 "Crowd Boo": ("crowd", ["boo", "reaction"], ["comedy", "game"]),
 "Crowd Cheer": ("crowd", ["cheer", "yay", "reaction"], ["karaoke", "raffle", "win"]),
 "Crowd Wow": ("crowd", ["wow", "ooh", "gasp", "reaction"], ["karaoke", "reveal", "comedy"]),
 "Encore Chant": ("crowd", ["encore", "chant", "applause"], ["karaoke", "last song"]),
 "Laugh Track": ("crowd", ["laugh", "sitcom", "reaction"], ["comedy", "karaoke"]),
 "Cha-Ching": ("sfx", ["cash register", "money", "ka-ching"], ["raffle", "giveaway", "win"]),
 "Countdown Tick": ("sfx", ["clock", "ticking", "countdown", "suspense"], ["raffle", "game"]),
 "Drumroll": ("sfx", ["drum roll", "drumroll", "suspense"], ["raffle", "reveal", "award"]),
 "Drumroll and Crash": ("sfx", ["drum roll", "drumroll", "cymbal", "crash", "suspense"], ["raffle", "reveal", "award"]),
 "Game Show Correct Ding": ("sfx", ["ding", "correct", "game show", "bell"], ["raffle", "trivia", "game"]),
 "Jackpot": ("sfx", ["slot machine", "jackpot", "casino", "money"], ["raffle", "giveaway", "win"]),
 "Game Show Losing Horn": ("sfx", ["big loss", "losing horn", "fail", "game show", "tv"], ["comedy", "raffle", "lose"]),
 "Rimshot": ("sfx", ["rimshot", "ba dum tss", "drums", "joke"], ["comedy", "toast"]),
 "Sad Trombone": ("sfx", ["sad trombone", "wah wah", "fail"], ["comedy", "lose"]),
 "Ta-Da": ("sfx", ["ta-da", "reveal", "fanfare"], ["raffle", "reveal", "win"]),
 "Victory Sting": ("sfx", ["victory", "win", "sting"], ["raffle", "win", "award"]),
 "Winner Fanfare": ("sfx", ["fanfare", "trumpet", "winner", "announcement"], ["raffle", "award", "win"]),
 "Wrong Buzzer": ("sfx", ["buzzer", "wrong", "fail", "game show"], ["trivia", "game", "comedy"]),
 "Ahh Fresh Scratch": ("scratch", ["scratch", "ahh", "fresh", "hip hop", "turntablism", "vocal"], ["transition", "hype"]),
 "Baby Scratch": ("scratch", ["scratch", "baby scratch", "turntablism"], ["transition"]),
 "Scratch": ("scratch", ["scratch", "turntablism"], ["transition"]),
}
ALIASES = {
 "sf": "steel fist", "sf2": "steel fist", "pixel works": "pixel works", "sk": "shadow klash",
 "shadow clash": "shadow klash", "cart": "tiny planet", "hero": "jump hero", "applause": "applause",
 "clap": "applause", "raffle": "raffle", "giveaway": "giveaway", "horn": "air horn", "airhorn": "air horn",
 "drum roll": "drumroll", "quiz show": "game show", "orbit": "orbit strike", "ar": "arena rush",
}
GAME_SHOW = {"Cha-Ching", "Countdown Tick", "Drumroll", "Drumroll and Crash", "Game Show Correct Ding", "Jackpot",
             "Game Show Losing Horn", "Rimshot", "Sad Trombone", "Ta-Da", "Victory Sting", "Winner Fanfare", "Wrong Buzzer"}
# Numbered takes (like a real library). Shadow Klash = exactly 5 files: Come Back Here 1/2, Finish Them, Final Blow, Crispy.
TAKES = {"Come Back Here": 2, "Perfect": 2, "KO": 2, "Flame Wave": 2, "Hero Coin": 2, "Air Horn": 8, "Applause Big": 3,
         "Crowd Cheer": 3, "Scratch": 4, "Baby Scratch": 2, "Riser": 3, "Bomb Drop": 2, "Rimshot": 2, "Sad Trombone": 2,
         "Reggae Gunshot": 2, "Rewind Pull Up": 2, "Laugh Track": 2}

def stem(name): return re.sub(r"(\s+\d+)?(\s+-\s+.*)?$", "", name).strip()

def folder_for(s):
    if s in VG: return "Video Games"
    t = OTHER[s][0]
    if t == "crowd": return "Crowd"
    if t == "scratch": return "Scratches"
    if s in GAME_SHOW: return "Game Show"
    return "DJ FX"

def tone(path, secs, freq, rate=44100):
    n = int(secs * rate)
    with wave.open(path, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(rate)
        fr = bytearray()
        for i in range(n):
            env = min(1.0, i / 400, (n - i) / 400)
            fr += struct.pack("<h", int(12000 * env * math.sin(2 * math.pi * freq * i / rate)))
        w.writeframes(bytes(fr))

def item_for(folder, name):   # tag_library.py logic, unchanged
    s = stem(name)
    it = {"file": f"{folder}/{name}.wav", "name": name, "folder": folder, "tags": [], "kind": "one-shot"}
    if s in VG:
        g, extra, said = VG[s]; fr, pub, gw = GAMES[g]
        it.update(type="voice line" if said and "music" not in extra else "game sfx", source=fr, publisher=pub, said=said or None)
        it["tags"] = ["video game", fr.lower(), pub.lower()] + gw + extra
        it["use"] = ["fun", "hype"] + (["win"] if "win" in extra else []) + (["comedy"] if "lose" in extra or "comedy" in extra else [])
    else:
        key = s if s in OTHER else ("Air Horn" if s.startswith("Air Horn") else None)
        t, tags, use = OTHER.get(key, ("sfx", [], []))
        it.update(type=t, source=None, publisher=None, said=None, use=use)
        it["tags"] = list(tags) + (["reggae", "dancehall"] if "Reggae" in name else [])
    it["origin"] = {"site": "youtube"}
    it["seconds"] = None
    it["tags"] = sorted(set(it["tags"]))
    return it

def embed(path, it):   # embed_id3.py logic, unchanged
    w = WAVE(path)
    if w.tags is None: w.add_tags()
    t = w.tags; t.clear()
    o = it.get("origin", {}); url = f"https://www.youtube.com/watch?v={o['id']}" if o.get("id") else ""
    use = ", ".join(it.get("use", []))
    t.add(TIT2(encoding=3, text=it["name"]))
    t.add(TPE1(encoding=3, text=it.get("source") or it["folder"]))
    t.add(TALB(encoding=3, text="OpenPad Sounds - " + it["folder"]))
    t.add(TCON(encoding=3, text=it.get("type") or "sfx"))
    t.add(COMM(encoding=3, lang="eng", desc="", text=", ".join(it["tags"])))
    t.add(TIT1(encoding=3, text=use)); t.add(GRP1(encoding=3, text=use))
    if it.get("publisher"): t.add(TPUB(encoding=3, text=it["publisher"]))
    for k, v in {"MF3D_SAID": it.get("said") or "", "MF3D_USE": use, "MF3D_ORIGIN": url,
                 "MF3D_TAGS": json.dumps({k: it.get(k) for k in ("name","folder","type","source","publisher","said","tags","use","kind","origin")}, separators=(",", ":"))}.items():
        if v: t.add(TXXX(encoding=3, desc=k, text=v))
    w.save()

def main():
    print(f"Step 1 of 4: clean {OUT}")
    if os.path.isdir(OUT): shutil.rmtree(OUT)
    os.makedirs(OUT)
    rnd = random.Random(7)

    print("Step 2 of 4: tagged library (v1, like embed_id3.py)")
    items = []
    for s in list(VG) + list(OTHER):
        n = TAKES.get(s, 1)
        for k in range(1, n + 1):
            name = f"{s} {k}" if n > 1 else s
            folder = folder_for(s)
            os.makedirs(os.path.join(OUT, folder), exist_ok=True)
            p = os.path.join(OUT, folder, name + ".wav")
            secs = round(rnd.uniform(0.3, 1.0), 2)
            tone(p, secs, rnd.choice([220, 330, 440, 550, 660, 880]))
            it = item_for(folder, name); it["seconds"] = secs
            embed(p, it); items.append(it)
    json.dump({"schema": 1, "updated": "2026-12-15", "aliases": ALIASES, "items": items},
              open(os.path.join(OUT, "_tags.json"), "w"), indent=1)
    mk = [i["name"] for i in items if "shadow klash" in i["tags"]]
    print(f"  {len(items)} tagged; Shadow Klash = {mk}")
    assert sorted(mk) == sorted(["Come Back Here 1", "Come Back Here 2", "Finish Them", "Final Blow", "Crispy"]), mk

    print("Step 3 of 4: untagged/ (speech, drum loop, song-like mp3)")
    ud = os.path.join(OUT, "untagged"); os.makedirs(ud)
    with tempfile.TemporaryDirectory() as td:
        aiff = os.path.join(td, "say.aiff")
        subprocess.run(["/usr/bin/say", "-o", aiff, "Come back here"], check=True)
        subprocess.run(["/usr/bin/afconvert", "-f", "WAVE", "-d", "LEI16@44100", aiff, os.path.join(ud, "Come Back Here Speech.wav")], check=True)
    # 4 bars @ 120 BPM = 8.0 s: kick on 1/3, snare on 2/4, closed hats on 8ths.
    rate = 44100; n = 8 * rate; buf = [0.0] * n; beat = rate // 2
    for b in range(16):
        st = b * beat
        if b % 2 == 0:
            for i in range(int(0.25 * rate)):
                if st + i < n: buf[st + i] += 0.9 * math.exp(-i / 3000) * math.sin(2 * math.pi * (50 + 80 * math.exp(-i / 800)) * i / rate)
        else:
            for i in range(int(0.15 * rate)):
                if st + i < n: buf[st + i] += 0.5 * math.exp(-i / 2000) * (rnd.random() * 2 - 1)
        for h in (0, beat // 2):
            for i in range(int(0.04 * rate)):
                if st + h + i < n: buf[st + h + i] += 0.2 * math.exp(-i / 300) * (rnd.random() * 2 - 1)
    with wave.open(os.path.join(ud, "Drum Loop 120 BPM.wav"), "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(rate)
        w.writeframes(b"".join(struct.pack("<h", int(max(-1, min(1, x)) * 30000)) for x in buf))
    # Song-like: an mp3 "from the user's library" with ID3v2.3 title/artist/BPM/key + a Serato-style GEOB (binary, keep byte-equal).
    song = os.path.join(ud, "Test Artist - Test Song (Hook).mp3")
    with tempfile.TemporaryDirectory() as td:
        src = os.path.join(td, "s.wav"); tone(src, 4.0, 440)
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", src, "-codec:a", "libmp3lame", "-b:a", "128k", "-id3v2_version", "0", "-write_xing", "0", song], check=True)
    tg = ID3()
    tg.add(TIT2(encoding=1, text="Test Song (Hook)")); tg.add(TPE1(encoding=1, text="Test Artist"))
    tg.add(TBPM(encoding=0, text="120")); tg.add(TKEY(encoding=0, text="8A"))
    tg.add(GEOB(encoding=0, mime="application/octet-stream", filename="", desc="Serato Markers2",
                data=bytes([0x01, 0x01]) + bytes(range(256)) + b"\xff\x00\xff\xe0end"))
    tg.save(song, v2_version=3)
    print("Step 4 of 4: check")
    for f in sorted(os.listdir(ud)): print("  untagged/" + f)
    print("DONE", OUT)

if __name__ == "__main__":
    main()
