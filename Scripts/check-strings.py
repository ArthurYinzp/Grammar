#!/usr/bin/env python3
"""Checks the interface translations in App/Localization/<lang>.lproj/Localizable.strings against the code.

The Swift compiler lists every localizable literal (Text("…"), Button("…"), String(localized: "…"), the
String.LocalizationValue inits of the Settings and design components) while it builds. This script builds the
app in release configuration with that list switched on (DEBUG-only screens stay out), then reports per language:

  missing   keys in the code with no translation (the app shows the English text)
  stale     translations whose key is no longer in the code
  format    translations whose %… codes differ from the key's (wrong count or type crashes or garbles text)

    Scripts/check-strings.py              report, exit 1 on missing or format problems
    Scripts/check-strings.py --keys       also print every key with its first source location (for translators)
    Scripts/check-strings.py --no-build   reuse the last build's list (build/strings/)

English is the development language: its keys are the English text, so en.lproj needs no entries.
Stdlib only.
"""
import argparse
import collections
import glob
import json
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LOC = os.path.join(ROOT, "App", "Localization")
OUT = os.path.join(ROOT, "build", "strings")
DATA = os.path.join(OUT, "stringsdata")
SCRATCH = os.path.join(OUT, "build")

# %@, %lld, %1$@, %.1f, %%: the codes the compiler writes for interpolations.
SPEC = re.compile(r"%(?:(\d+)\$)?([-+ #0]*\d*(?:\.\d+)?(?:ll|l|h|hh|z|t|j|q|L)?[@dDuUxXoOfeEgGcCsSpaAF]|%)")


def build():
    os.makedirs(DATA, exist_ok=True)
    # The compiler writes a file per compiled source, so an up-to-date build writes nothing: start clean.
    for f in glob.glob(os.path.join(DATA, "*.stringsdata")):
        os.remove(f)
    subprocess.run(["rm", "-rf", SCRATCH], check=True)
    cmd = ["swift", "build", "-c", "release", "--product", "Grammar", "--scratch-path", SCRATCH,
           "-Xswiftc", "-emit-localized-strings", "-Xswiftc", "-emit-localized-strings-path", "-Xswiftc", DATA]
    print("Building to list the strings (release configuration)…", file=sys.stderr)
    r = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit(r.stdout[-4000:] + r.stderr[-4000:])


def code_keys():
    keys = collections.OrderedDict()
    for f in sorted(glob.glob(os.path.join(DATA, "*.stringsdata"))):
        with open(f, encoding="utf-8") as fh:
            d = json.load(fh)
        src = os.path.relpath(d["source"], ROOT)
        for table, items in d["tables"].items():
            if table != "Localizable":
                continue
            for it in items:
                line = it.get("location", {}).get("startingLine", "?")
                keys.setdefault(it["key"], []).append(f"{src}:{line}")
    if not keys:
        sys.exit("No strings found; run without --no-build.")
    return keys


def read_strings(path):
    out = subprocess.run(["plutil", "-convert", "json", "-o", "-", path], capture_output=True, text=True)
    if out.returncode != 0:
        sys.exit(f"{path}: {out.stderr.strip()}")
    return json.loads(out.stdout)


def specs(s):
    """The %… codes as a sorted list of (position, type); unnumbered codes count up from 1."""
    found, n = [], 0
    for m in SPEC.finditer(s):
        if m.group(2) == "%":
            continue
        n += 1
        pos = int(m.group(1)) if m.group(1) else n
        kind = m.group(2)[-1]
        kind = {"D": "d", "U": "u", "i": "d"}.get(kind, kind)
        found.append((pos, kind))
    return sorted(found)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--no-build", action="store_true")
    ap.add_argument("--keys", action="store_true")
    args = ap.parse_args()
    if not args.no_build:
        build()
    keys = code_keys()
    if args.keys:
        for k, locs in keys.items():
            print(f"{json.dumps(k, ensure_ascii=False)}\t{locs[0]}")
    bad = False
    for path in sorted(glob.glob(os.path.join(LOC, "*.lproj", "Localizable.strings"))):
        lang = os.path.basename(os.path.dirname(path)).removesuffix(".lproj")
        if lang == "en":
            continue
        tr = read_strings(path)
        missing = [k for k in keys if k not in tr]
        stale = [k for k in tr if k not in keys]
        fmt = [k for k in tr if k in keys and specs(k) != specs(tr[k])]
        print(f"{lang}: {len(keys)} keys, {len(missing)} missing, {len(stale)} stale, {len(fmt)} format")
        for k in missing:
            print(f"  missing  {json.dumps(k, ensure_ascii=False)}  ({keys[k][0]})")
        for k in stale:
            print(f"  stale    {json.dumps(k, ensure_ascii=False)}")
        for k in fmt:
            print(f"  format   {json.dumps(k, ensure_ascii=False)} → {json.dumps(tr[k], ensure_ascii=False)}")
        bad |= bool(missing or fmt)
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
