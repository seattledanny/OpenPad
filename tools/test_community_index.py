#!/usr/bin/env python3
"""Tests for tools/build-community-index.py.

    python3 -m unittest -v tools/test_community_index.py

Each test copies schemas/ and the shipped profiles into a temp folder, adds good or
bad community files, and runs the checker there. Standard library only.
"""

import copy
import importlib.util
import io
import json
import os
import shutil
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)

_spec = importlib.util.spec_from_file_location("bci", os.path.join(HERE, "build-community-index.py"))
bci = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(bci)


def load(rel):
    with open(os.path.join(REPO, rel), encoding="utf-8") as f:
        return json.load(f)


def read_abs(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


def load_abs(path):
    return json.loads(read_abs(path))


GOOD_DEVICE = load("community/devices/synido-tempopad.json")
GOOD_MAPPING = load("community/mappings/party-buttons.json")
GOOD_LAYOUT = load("community/layouts/party-starter.json")


class Base(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp(prefix="openpad-community-")
        shutil.copytree(os.path.join(REPO, "schemas"), os.path.join(self.root, "schemas"))
        shutil.copytree(os.path.join(REPO, "Resources", "profiles"),
                        os.path.join(self.root, "Resources", "profiles"))
        for k in ("devices", "mappings", "layouts"):
            os.makedirs(os.path.join(self.root, "community", k))

    def tearDown(self):
        shutil.rmtree(self.root, ignore_errors=True)

    def put(self, rel, obj):
        path = os.path.join(self.root, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        if isinstance(obj, (bytes, str)):
            with open(path, "wb") as f:
                f.write(obj.encode("utf-8") if isinstance(obj, str) else obj)
        else:
            with open(path, "w", encoding="utf-8") as f:
                json.dump(obj, f, indent=2)
        return path

    def run_main(self, *args):
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            code = bci.main(["--root", self.root] + list(args))
        return code, out.getvalue(), err.getvalue()

    def put_good(self):
        self.put("community/devices/synido-tempopad.json", GOOD_DEVICE)
        self.put("community/mappings/party-buttons.json", GOOD_MAPPING)
        self.put("community/layouts/party-starter.json", GOOD_LAYOUT)

    def assertBad(self, *needles):
        code, _, err = self.run_main("--check")
        self.assertEqual(code, 1, "expected a failure, got none. stderr: " + err)
        for n in needles:
            self.assertIn(n, err)
        return err


class GoodFiles(Base):
    def test_repo_community_passes(self):
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            code = bci.main(["--root", REPO, "--check"])
        self.assertEqual(code, 0, err.getvalue())

    def test_repo_index_is_current(self):
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            code = bci.main(["--root", REPO, "--stale"])
        self.assertEqual(code, 0, err.getvalue())

    def test_build_index(self):
        self.put_good()
        self.put("community/devices/README.md", "# Devices\n")
        code, out, err = self.run_main()
        self.assertEqual(code, 0, err)
        ipath = os.path.join(self.root, "community", "index.json")
        idx = load_abs(ipath)
        self.assertEqual(idx["schema"], 1)
        self.assertRegex(idx["generated"], r"^\d{4}-\d{2}-\d{2}T")
        by = {i["id"]: i for i in idx["items"]}
        self.assertEqual(sorted(by), ["devices/synido-tempopad", "layouts/party-starter", "mappings/party-buttons"])
        d = by["devices/synido-tempopad"]
        self.assertEqual(d["kind"], "device")
        self.assertIs(d["verified"], False)
        self.assertEqual(d["device"], "synido-tempopad")
        self.assertEqual(d["rawUrl"], "https://raw.githubusercontent.com/seattledanny/OpenPad/main/community/devices/synido-tempopad.json")
        lay = by["layouts/party-starter"]
        self.assertIs(lay["hasSounds"], False)
        self.assertEqual(lay["device"], "mf3d")
        self.assertNotIn("verified", lay)
        self.assertEqual(by["mappings/party-buttons"]["device"], "mf3d")
        # stays stable: a second build keeps the same text, and --stale passes
        before = read_abs(ipath)
        self.assertEqual(self.run_main()[0], 0)
        self.assertEqual(before, read_abs(ipath))
        self.assertEqual(self.run_main("--stale")[0], 0)

    def test_stale_index_fails(self):
        self.put_good()
        self.assertEqual(self.run_main()[0], 0)
        lay = copy.deepcopy(GOOD_LAYOUT)
        lay["name"] = "Party Starter 2"
        self.put("community/layouts/party-starter-2.json", lay)
        code, _, err = self.run_main("--stale")
        self.assertEqual(code, 1)
        self.assertIn("out of date", err)

    def test_mapping_can_use_community_device(self):
        dev = copy.deepcopy(GOOD_DEVICE)
        dev["id"] = "my-pad"
        dev["controls"] = [{"key": "knob-1", "kind": "knob", "ch": 1, "cc": 21, "label": "Knob 1"}]
        self.put("community/devices/my-pad.json", dev)
        m = {"schema": 1, "kind": "mapping", "name": "Knob volume", "device": "my-pad",
             "controls": {"knob-1": {"job": "masterVolume"}}}
        self.put("community/mappings/knob-volume.json", m)
        code, _, err = self.run_main("--check")
        self.assertEqual(code, 0, err)

    def test_validator_on_shipped_profiles_as_devices(self):
        # Shipped profiles + the new keys must pass the device schema.
        v = bci.load_schemas(REPO)["device"]
        for fn in os.listdir(os.path.join(REPO, "Resources", "profiles")):
            if not fn.endswith(".json") or fn.endswith(".schema.json"):
                continue
            p = load("Resources/profiles/" + fn)
            p.setdefault("schema", 1)
            p["kind"] = "device"
            p.setdefault("name", p["id"])
            self.assertEqual(v.errors(p), [], fn)


class BadFiles(Base):
    def test_bad_json(self):
        self.put("community/layouts/broken.json", '{"schema": 1, "kind": "layout",')
        self.assertBad("broken.json", "not valid JSON")

    def test_duplicate_keys(self):
        self.put("community/layouts/dupe.json", '{"schema":1,"schema":1}')
        self.assertBad("duplicate key")

    def test_wrong_kind_for_folder(self):
        self.put("community/layouts/party-buttons.json", GOOD_MAPPING)
        self.assertBad("\"kind\" should be 'layout'")

    def test_missing_required(self):
        lay = copy.deepcopy(GOOD_LAYOUT)
        del lay["grid"]
        self.put("community/layouts/no-grid.json", lay)
        self.assertBad("missing 'grid'")

    def test_unknown_top_key(self):
        lay = copy.deepcopy(GOOD_LAYOUT)
        lay["surprise"] = 1
        self.put("community/layouts/extra.json", lay)
        self.assertBad("unknown key 'surprise'")

    def test_sounds_included_rejected(self):
        lay = copy.deepcopy(GOOD_LAYOUT)
        lay["sounds"]["air-horn"]["included"] = True
        lay["sounds"]["air-horn"]["path"] = "sounds/air-horn.wav"
        self.put("community/layouts/with-audio.json", lay)
        self.assertBad("can't include audio")

    def test_included_needs_path(self):
        lay = copy.deepcopy(GOOD_LAYOUT)
        lay["sounds"]["air-horn"]["included"] = True
        self.put("community/layouts/no-path.json", lay)
        self.assertBad("missing 'path'")

    def test_audio_file_rejected(self):
        self.put("community/layouts/air-horn.wav", b"RIFF0000WAVE")
        self.assertBad("only .json files")

    def test_pad_with_file_rejected(self):
        lay = copy.deepcopy(GOOD_LAYOUT)
        lay["banks"][0]["pads"][0]["file"] = "samples/airhorn.wav"
        self.put("community/layouts/has-file.json", lay)
        self.assertBad("'file' not allowed")

    def test_sound_pad_needs_known_sound(self):
        lay = copy.deepcopy(GOOD_LAYOUT)
        lay["banks"][0]["pads"][0]["sound"] = "nope"
        self.put("community/layouts/missing-sound.json", lay)
        self.assertBad("'nope' is not in sounds")

    def test_sound_file_with_folder_rejected(self):
        lay = copy.deepcopy(GOOD_LAYOUT)
        lay["sounds"]["air-horn"]["file"] = "../../etc/passwd"
        self.put("community/layouts/traversal.json", lay)
        self.assertBad("sounds.air-horn.file")

    def test_too_many_pads(self):
        lay = copy.deepcopy(GOOD_LAYOUT)
        lay["grid"] = {"rows": 2, "cols": 2}
        self.put("community/layouts/small.json", lay)
        self.assertBad("16 pads, grid has 4")

    def test_too_big(self):
        lay = copy.deepcopy(GOOD_LAYOUT)
        lay["description"] = "x" * 1000
        lay["_pad"] = "y" * (210 * 1024)
        self.put("community/layouts/huge.json", lay)
        self.assertBad("limit is 200 KB")

    def test_odd_file_names(self):
        self.put("community/layouts/Party Starter!.json", GOOD_LAYOUT)
        self.assertBad("lower-case letters")

    def test_file_outside_kind_folders(self):
        self.put("community/other/party-starter.json", GOOD_LAYOUT)
        self.assertBad("files go in community/devices")

    def test_nested_folder_rejected(self):
        self.put("community/layouts/sub/party-starter.json", GOOD_LAYOUT)
        self.assertBad("files go in community/devices")

    def test_device_id_must_match_file(self):
        self.put("community/devices/other-name.json", GOOD_DEVICE)
        self.assertBad("must match the file name")

    def test_device_bad_id_chars(self):
        dev = copy.deepcopy(GOOD_DEVICE)
        dev["id"] = "Bad_ID"
        self.put("community/devices/bad-id.json", dev)
        self.assertBad("devices/bad-id.json: id")

    def test_device_needs_sources(self):
        dev = copy.deepcopy(GOOD_DEVICE)
        dev["sources"] = []
        self.put("community/devices/synido-tempopad.json", dev)
        self.assertBad("sources")

    def test_device_pad_count(self):
        dev = copy.deepcopy(GOOD_DEVICE)
        dev["pads"] = dev["pads"][:15]
        self.put("community/devices/synido-tempopad.json", dev)
        self.assertBad("has 15 entries, grid needs 16")

    def test_device_duplicate_message(self):
        dev = copy.deepcopy(GOOD_DEVICE)
        dev["pads"][1] = dict(dev["pads"][0])
        self.put("community/devices/synido-tempopad.json", dev)
        self.assertBad("same message as pads[0]")

    def test_device_note_and_cc(self):
        dev = copy.deepcopy(GOOD_DEVICE)
        dev["pads"][0] = {"ch": 1, "note": 1, "cc": 2}
        self.put("community/devices/synido-tempopad.json", dev)
        self.assertBad("exactly one of 'note' or 'cc'")

    def test_device_bad_control_kind(self):
        dev = copy.deepcopy(GOOD_DEVICE)
        dev["controls"] = [{"key": "k1", "kind": "slider", "ch": 1, "cc": 1}]
        self.put("community/devices/synido-tempopad.json", dev)
        self.assertBad("controls[0].kind")

    def test_device_channel_range(self):
        dev = copy.deepcopy(GOOD_DEVICE)
        dev["pads"][0]["ch"] = 0
        self.put("community/devices/synido-tempopad.json", dev)
        self.assertBad("pads[0].ch: 0 is below 1")

    def test_verified_must_be_bool(self):
        dev = copy.deepcopy(GOOD_DEVICE)
        dev["verified"] = "yes"
        self.put("community/devices/synido-tempopad.json", dev)
        self.assertBad("verified: should be boolean")

    def test_mapping_unknown_device(self):
        m = copy.deepcopy(GOOD_MAPPING)
        m["device"] = "no-such-pad"
        self.put("community/mappings/party-buttons.json", m)
        self.assertBad("not a known device")

    def test_mapping_bad_job(self):
        m = copy.deepcopy(GOOD_MAPPING)
        m["sides"]["left-1"]["job"] = "launchRockets"
        self.put("community/mappings/party-buttons.json", m)
        self.assertBad("sides.left-1.job")

    def test_mapping_bad_press(self):
        m = copy.deepcopy(GOOD_MAPPING)
        m["sides"]["left-1"]["press"] = "Smash"
        self.put("community/mappings/party-buttons.json", m)
        self.assertBad("sides.left-1.press")

    def test_mapping_bad_control_job(self):
        m = copy.deepcopy(GOOD_MAPPING)
        m["controls"] = {"knob-1": {"job": "filter"}}
        self.put("community/mappings/party-buttons.json", m)
        self.assertBad("controls.knob-1.job")

    def test_bad_created_date(self):
        m = copy.deepcopy(GOOD_MAPPING)
        m["created"] = "last Tuesday"
        self.put("community/mappings/party-buttons.json", m)
        self.assertBad("created")

    def test_symlink_rejected(self):
        target = self.put("elsewhere.json", GOOD_LAYOUT)
        os.symlink(target, os.path.join(self.root, "community", "layouts", "link.json"))
        self.assertBad("links are not allowed")

    def test_ds_store_rejected(self):
        self.put("community/layouts/.DS_Store", b"\0")
        self.assertBad("remove this Mac file")


class Manifest(unittest.TestCase):
    def setUp(self):
        self.v = bci.load_schemas(REPO)["manifest"]
        self.good = {"schema": 1, "format": "openpad", "kind": "layout", "name": "Party Starter",
                     "item": "layout.json", "sounds": [], "hasSounds": False,
                     "app": "OpenPad 0.8.0", "created": "2026-12-18T10:00:00Z"}

    def test_good(self):
        self.assertEqual(self.v.errors(self.good), [])
        g = dict(self.good, hasSounds=True, sounds=["sounds/air-horn.wav"])
        self.assertEqual(self.v.errors(g), [])

    def test_item_must_match_kind(self):
        self.assertTrue(self.v.errors(dict(self.good, item="device.json")))

    def test_sounds_vs_hasSounds(self):
        self.assertTrue(self.v.errors(dict(self.good, sounds=["sounds/a.wav"])))
        self.assertTrue(self.v.errors(dict(self.good, hasSounds=True, sounds=[])))

    def test_sound_paths_stay_inside(self):
        for bad in ("../x.wav", "sounds/../x.wav", "/etc/passwd", "sounds/a/b.wav", "x.wav", "sounds/.hidden"):
            g = dict(self.good, hasSounds=True, sounds=[bad])
            self.assertTrue(self.v.errors(g), bad)

    def test_wrong_format(self):
        self.assertTrue(self.v.errors(dict(self.good, format="zip")))


class Validator(unittest.TestCase):
    def test_bool_is_not_integer(self):
        v = bci.Validator({"type": "integer"})
        self.assertTrue(v.errors(True))
        self.assertEqual(v.errors(3), [])

    def test_const_true_not_one(self):
        self.assertTrue(bci.Validator({"const": True}).errors(1))

    def test_unsupported_keyword_raises(self):
        with self.assertRaises(bci.SchemaError):
            bci.Validator({"dependentRequired": {}}).errors({})


class TestIndex(unittest.TestCase):
    def test_test_index_paths_exist(self):
        t = load("community/test-index.json")
        self.assertEqual(t["schema"], 1)
        self.assertTrue(3 <= len(t["items"]) <= 5)
        for i in t["items"]:
            self.assertTrue(os.path.isfile(os.path.join(REPO, i["path"])), i["path"])
            self.assertTrue(i["rawUrl"].endswith("/main/" + i["path"]))
            for k in ("kind", "id", "name", "device", "author", "path", "rawUrl"):
                self.assertIn(k, i)


if __name__ == "__main__":
    unittest.main()
