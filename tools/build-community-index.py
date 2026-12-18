#!/usr/bin/env python3
"""Check the community library and build community/index.json.

    python3 tools/build-community-index.py           # check, then write community/index.json
    python3 tools/build-community-index.py --check   # check only (exit 1 on any bad file)
    python3 tools/build-community-index.py --stale   # check, and exit 1 if index.json is out of date
    python3 tools/build-community-index.py --root DIR  # run on another copy of the repo (tests)

Python standard library only. JSON files are checked against schemas/<kind>.schema.json
with a small built-in validator (the subset of JSON Schema 2020-12 the schemas use),
plus rules a schema can't say (pad counts, no audio in the community, file size, names).
"""

import argparse
import datetime
import json
import os
import re
import sys

KINDS = {"devices": "device", "mappings": "mapping", "layouts": "layout"}
MAX_BYTES = 200 * 1024
NAME_RE = re.compile(r"^[a-z0-9][a-z0-9-]{0,60}\.json$")
RAW_BASE = "https://raw.githubusercontent.com/seattledanny/OpenPad/main/"
SKIP_TOP = {"index.json", "test-index.json", "README.md"}


# ---------------------------------------------------------------- validator

class SchemaError(Exception):
    """The schema uses something this small validator doesn't support."""


ANNOTATIONS = {"$schema", "$id", "title", "description", "default", "$comment", "$defs", "examples"}
KEYWORDS = {
    "type", "const", "enum", "required", "properties", "patternProperties",
    "additionalProperties", "propertyNames", "items", "minItems", "maxItems",
    "uniqueItems", "minimum", "maximum", "minLength", "maxLength", "pattern",
    "$ref", "oneOf", "anyOf", "allOf", "not", "if", "then", "else",
}


def _type_ok(value, t):
    if t == "object":
        return isinstance(value, dict)
    if t == "array":
        return isinstance(value, list)
    if t == "string":
        return isinstance(value, str)
    if t == "boolean":
        return isinstance(value, bool)
    if t == "null":
        return value is None
    if t == "integer":
        return isinstance(value, int) and not isinstance(value, bool)
    if t == "number":
        return isinstance(value, (int, float)) and not isinstance(value, bool)
    raise SchemaError("unknown type %r" % t)


def _same(a, b):
    # JSON equality: true != 1
    if isinstance(a, bool) or isinstance(b, bool):
        return type(a) is type(b) and a == b
    return a == b


def _where(path):
    return path or "(top)"


class Validator:
    def __init__(self, schema):
        self.root = schema

    def resolve(self, ref):
        if not ref.startswith("#/"):
            raise SchemaError("only local $ref is supported: %s" % ref)
        node = self.root
        for part in ref[2:].split("/"):
            node = node[part.replace("~1", "/").replace("~0", "~")]
        return node

    def _type_fits(self, value, schema):
        while isinstance(schema, dict) and "$ref" in schema and "type" not in schema:
            schema = self.resolve(schema["$ref"])
        if not isinstance(schema, dict) or "type" not in schema:
            return True
        types = schema["type"] if isinstance(schema["type"], list) else [schema["type"]]
        return any(_type_ok(value, t) for t in types)

    def errors(self, value, schema=None, path=""):
        if schema is None:
            schema = self.root
        out = []
        if schema is True or schema == {}:
            return out
        if schema is False:
            return ["%s: not allowed here" % _where(path)]
        for k in schema:
            if k not in KEYWORDS and k not in ANNOTATIONS:
                raise SchemaError("unsupported keyword %r" % k)
        e = out.append

        if "$ref" in schema:
            out += self.errors(value, self.resolve(schema["$ref"]), path)
        if "type" in schema:
            types = schema["type"] if isinstance(schema["type"], list) else [schema["type"]]
            if not any(_type_ok(value, t) for t in types):
                e("%s: should be %s" % (_where(path), " or ".join(types)))
                return out
        if "const" in schema and not _same(value, schema["const"]):
            e("%s: should be %s" % (_where(path), json.dumps(schema["const"])))
        if "enum" in schema and not any(_same(value, x) for x in schema["enum"]):
            e("%s: should be one of %s" % (_where(path), ", ".join(json.dumps(x) for x in schema["enum"])))

        if isinstance(value, str):
            if "minLength" in schema and len(value) < schema["minLength"]:
                e("%s: too short" % _where(path))
            if "maxLength" in schema and len(value) > schema["maxLength"]:
                e("%s: too long (max %d)" % (_where(path), schema["maxLength"]))
            if "pattern" in schema and not re.search(schema["pattern"], value):
                e("%s: %r has characters or a shape that isn't allowed" % (_where(path), value))
        if isinstance(value, (int, float)) and not isinstance(value, bool):
            if "minimum" in schema and value < schema["minimum"]:
                e("%s: %s is below %s" % (_where(path), value, schema["minimum"]))
            if "maximum" in schema and value > schema["maximum"]:
                e("%s: %s is above %s" % (_where(path), value, schema["maximum"]))

        if isinstance(value, list):
            if "minItems" in schema and len(value) < schema["minItems"]:
                e("%s: needs at least %d item(s)" % (_where(path), schema["minItems"]))
            if "maxItems" in schema and len(value) > schema["maxItems"]:
                e("%s: at most %d item(s)" % (_where(path), schema["maxItems"]))
            if schema.get("uniqueItems"):
                seen = []
                for x in value:
                    if any(_same(x, y) for y in seen):
                        e("%s: has a duplicate %s" % (_where(path), json.dumps(x)))
                        break
                    seen.append(x)
            if "items" in schema:
                for i, x in enumerate(value):
                    out += self.errors(x, schema["items"], "%s[%d]" % (path, i))

        if isinstance(value, dict):
            for r in schema.get("required", []):
                if r not in value:
                    e("%s: missing %r" % (_where(path), r))
            props = schema.get("properties", {})
            pats = schema.get("patternProperties", {})
            for k, v in value.items():
                sub = "%s.%s" % (path, k) if path else k
                if "propertyNames" in schema:
                    for msg in self.errors(k, schema["propertyNames"], sub):
                        e("%s: bad key name %r" % (sub, k))
                        break
                matched = False
                if k in props:
                    matched = True
                    out += self.errors(v, props[k], sub)
                for p, ps in pats.items():
                    if re.search(p, k):
                        matched = True
                        out += self.errors(v, ps, sub)
                if not matched and "additionalProperties" in schema:
                    ap = schema["additionalProperties"]
                    if ap is False:
                        e("%s: unknown key %r" % (_where(path), k))
                    else:
                        out += self.errors(v, ap, sub)

        if "allOf" in schema:
            for s in schema["allOf"]:
                out += self.errors(value, s, path)
        if "anyOf" in schema:
            if not any(not self.errors(value, s, path) for s in schema["anyOf"]):
                e("%s: doesn't match any allowed shape" % _where(path))
        if "oneOf" in schema:
            n = sum(1 for s in schema["oneOf"] if not self.errors(value, s, path))
            if n == 0:
                fits = [s for s in schema["oneOf"] if self._type_fits(value, s)]
                if len(fits) == 1 and len(schema["oneOf"]) > 1:
                    # e.g. a pad is null or a message: show why the message is wrong
                    out += self.errors(value, fits[0], path)
                    fits = None
            else:
                fits = []
            if n != 1 and fits is not None:
                if isinstance(value, dict) and all("required" in s for s in schema["oneOf"]):
                    keys = " or ".join(repr(s["required"][0]) for s in schema["oneOf"])
                    e("%s: give exactly one of %s" % (_where(path), keys))
                else:
                    e("%s: should match exactly one allowed shape (matched %d)" % (_where(path), n))
        if "not" in schema and not self.errors(value, schema["not"], path):
            if isinstance(schema["not"], dict) and list(schema["not"]) == ["required"]:
                e("%s: %s not allowed here" % (_where(path), ", ".join(repr(x) for x in schema["not"]["required"])))
            else:
                e("%s: not allowed here" % _where(path))
        if "if" in schema:
            if not self.errors(value, schema["if"], path):
                if "then" in schema:
                    out += self.errors(value, schema["then"], path)
            elif "else" in schema:
                out += self.errors(value, schema["else"], path)
        return out


# ---------------------------------------------------------------- loading

def _no_dupes(pairs):
    d = {}
    for k, v in pairs:
        if k in d:
            raise ValueError("duplicate key %r" % k)
        d[k] = v
    return d


def _bad_constant(name):
    raise ValueError("%s is not valid JSON" % name)


def load_json(path):
    with open(path, "rb") as f:
        raw = f.read()
    text = raw.decode("utf-8")  # raises on non-UTF-8
    if text.startswith("﻿"):
        raise ValueError("file starts with a BOM; save as plain UTF-8")
    return json.loads(text, object_pairs_hook=_no_dupes, parse_constant=_bad_constant)


def load_schemas(root):
    out = {}
    for kind in ("device", "mapping", "layout", "manifest"):
        out[kind] = Validator(load_json(os.path.join(root, "schemas", kind + ".schema.json")))
    return out


def builtin_device_ids(root):
    ids = set()
    d = os.path.join(root, "Resources", "profiles")
    if os.path.isdir(d):
        for fn in os.listdir(d):
            if fn.endswith(".json") and not fn.endswith(".schema.json"):
                try:
                    j = load_json(os.path.join(d, fn))
                    if isinstance(j, dict) and isinstance(j.get("id"), str):
                        ids.add(j["id"])
                except (ValueError, UnicodeDecodeError, OSError):
                    pass
    return ids


# ---------------------------------------------------------------- extra rules

def msg_key(m):
    if not isinstance(m, dict):
        return None
    return (m.get("ch"), "note" if "note" in m else "cc", m.get("note", m.get("cc")))


def device_rules(doc, stem):
    errs = []
    if doc.get("id") != stem:
        errs.append("id %r must match the file name (%s.json)" % (doc.get("id"), stem))
    g = doc.get("grid", {})
    rows, cols, pads = g.get("rows"), g.get("cols"), doc.get("pads", [])
    if isinstance(rows, int) and isinstance(cols, int):
        if rows * cols > 16:
            errs.append("grid: rows x cols is %d; 16 is the most for now" % (rows * cols))
        if len(pads) != rows * cols:
            errs.append("pads: has %d entries, grid needs %d (rows x cols)" % (len(pads), rows * cols))
    if pads and all(p is None for p in pads):
        errs.append("pads: at least one pad must not be null")
    seen = {}
    for i, p in enumerate(pads):
        k = msg_key(p)
        if k is None:
            continue
        if k in seen:
            errs.append("pads[%d]: sends the same message as pads[%d]" % (i, seen[k]))
        seen[k] = i
    keys = [c.get("key") for c in doc.get("sides", []) + doc.get("controls", []) if isinstance(c, dict)]
    dup = sorted({k for k in keys if keys.count(k) > 1 and k is not None})
    if dup:
        errs.append("sides/controls: key used twice: %s" % ", ".join(dup))
    if not doc.get("sources"):
        errs.append("sources: list at least one link to the maker's MIDI chart or manual")
    return errs


def mapping_rules(doc, known_devices):
    errs = []
    dev = doc.get("device")
    if isinstance(dev, str) and dev not in known_devices:
        errs.append("device: %r is not a known device (add its device file first)" % dev)
    return errs


def layout_rules(doc):
    errs = []
    g = doc.get("grid", {})
    rows, cols = g.get("rows"), g.get("cols")
    sounds = doc.get("sounds", {}) if isinstance(doc.get("sounds"), dict) else {}
    used = set()
    ns = []
    for bi, b in enumerate(doc.get("banks", [])):
        if not isinstance(b, dict):
            continue
        ns.append(b.get("n"))
        pads = b.get("pads", [])
        if isinstance(rows, int) and isinstance(cols, int) and len(pads) > rows * cols:
            errs.append("banks[%d].pads: %d pads, grid has %d" % (bi, len(pads), rows * cols))
        for pi, p in enumerate(pads):
            if isinstance(p, dict) and p.get("type") == "sound" and isinstance(p.get("sound"), str):
                used.add(p["sound"])
                if p["sound"] not in sounds:
                    errs.append("banks[%d].pads[%d]: sound %r is not in sounds" % (bi, pi, p["sound"]))
    dup = sorted({n for n in ns if ns.count(n) > 1 and n is not None})
    if dup:
        errs.append("banks: bank number used twice: %s" % ", ".join(str(n) for n in dup))
    for sid, s in sounds.items():
        if isinstance(s, dict) and (s.get("included") or "path" in s):
            errs.append("sounds.%s: community layouts can't include audio; set included to false and drop path" % sid)
    return errs


# ---------------------------------------------------------------- walk + index

def rel(root, path):
    return os.path.relpath(path, root).replace(os.sep, "/")


def scan(root):
    """Returns (items, errors). errors is a list of 'path: message' strings."""
    schemas = load_schemas(root)
    cdir = os.path.join(root, "community")
    errors, items, docs = [], [], []
    if not os.path.isdir(cdir):
        return [], ["community/: folder not found"]

    for dirpath, dirnames, filenames in os.walk(cdir):
        dirnames.sort()
        for fn in sorted(filenames):
            full = os.path.join(dirpath, fn)
            r = rel(root, full)
            parts = r.split("/")
            if os.path.islink(full):
                errors.append("%s: links are not allowed" % r)
                continue
            if len(parts) == 2 and fn in SKIP_TOP:
                continue
            if len(parts) == 3 and parts[1] in KINDS and fn == "README.md":
                continue
            if fn == ".DS_Store":
                errors.append("%s: remove this Mac file" % r)
                continue
            if len(parts) != 3 or parts[1] not in KINDS:
                errors.append("%s: files go in community/devices, community/mappings or community/layouts" % r)
                continue
            if not fn.endswith(".json"):
                errors.append("%s: only .json files here (the community never includes audio)" % r)
                continue
            if not NAME_RE.match(fn):
                errors.append("%s: name the file with lower-case letters, digits and - only, like my-layout.json" % r)
                continue
            size = os.path.getsize(full)
            if size > MAX_BYTES:
                errors.append("%s: file is %d KB; the limit is 200 KB" % (r, size // 1024))
                continue
            try:
                doc = load_json(full)
            except (ValueError, UnicodeDecodeError) as ex:
                errors.append("%s: not valid JSON (%s)" % (r, ex))
                continue
            kind = KINDS[parts[1]]
            if not isinstance(doc, dict):
                errors.append("%s: should be a JSON object" % r)
                continue
            if doc.get("kind") != kind:
                errors.append("%s: \"kind\" should be %r for a file in community/%s" % (r, kind, parts[1]))
                continue
            errs = schemas[kind].errors(doc)
            docs.append((r, kind, doc, errs))

    known = builtin_device_ids(root) | {d.get("id") for r, k, d, e in docs if k == "device" and not e}
    for r, kind, doc, errs in docs:
        stem = r.rsplit("/", 1)[1][:-5]
        if not errs:
            if kind == "device":
                errs = device_rules(doc, stem)
            elif kind == "mapping":
                errs = mapping_rules(doc, known)
            else:
                errs = layout_rules(doc)
        if errs:
            errors += ["%s: %s" % (r, m) for m in errs]
            continue
        item = {
            "kind": kind,
            "id": r[len("community/"):-len(".json")],
            "name": doc["name"],
            "device": doc.get("id") if kind == "device" else doc.get("device"),
            "author": doc.get("author"),
        }
        if kind == "device":
            item["verified"] = bool(doc.get("verified", doc.get("learned", False)))
        if kind == "layout":
            item["hasSounds"] = any(isinstance(s, dict) and s.get("included") for s in doc.get("sounds", {}).values())
        item["path"] = r
        item["rawUrl"] = RAW_BASE + r
        items.append(item)
    items.sort(key=lambda x: x["path"])
    return items, errors


def make_index(items, old=None):
    if old and isinstance(old, dict) and old.get("items") == items and old.get("generated"):
        generated = old["generated"]
    else:
        generated = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    return {"schema": 1, "generated": generated, "items": items}


def dumps(obj):
    return json.dumps(obj, indent=2, ensure_ascii=False) + "\n"


def main(argv=None):
    ap = argparse.ArgumentParser(description="Check the community library and build community/index.json.")
    ap.add_argument("--root", default=os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                    help="repo folder (default: this repo)")
    g = ap.add_mutually_exclusive_group()
    g.add_argument("--check", action="store_true", help="check files only, don't write")
    g.add_argument("--stale", action="store_true", help="check files and fail if index.json is out of date")
    a = ap.parse_args(argv)

    try:
        items, errors = scan(a.root)
    except SchemaError as ex:
        print("Schema problem: %s" % ex, file=sys.stderr)
        return 2
    if errors:
        print("Found %d problem(s):" % len(errors), file=sys.stderr)
        for m in errors:
            print("  - " + m, file=sys.stderr)
        return 1

    ipath = os.path.join(a.root, "community", "index.json")
    old = None
    if os.path.exists(ipath):
        try:
            old = load_json(ipath)
        except (ValueError, UnicodeDecodeError):
            old = None

    if a.check:
        print("OK: %d community file(s) pass." % len(items))
        return 0
    if a.stale:
        if not old or old.get("schema") != 1 or old.get("items") != items:
            print("community/index.json is out of date. Run: python3 tools/build-community-index.py", file=sys.stderr)
            return 1
        print("OK: %d file(s) pass and index.json is up to date." % len(items))
        return 0

    text = dumps(make_index(items, old))
    with open(ipath, "w", encoding="utf-8") as f:
        f.write(text)
    print("Wrote community/index.json (%d item(s))." % len(items))
    return 0


if __name__ == "__main__":
    sys.exit(main())
