#!/usr/bin/env python3
"""False positives of the bundled Skills on text taken as correct.

    python3 eval/skills_report.py <file.txt> ...     one paragraph per line

Prints findings per 1,000 words by severity, and every finding marked as an error with its context (`-v`: all of them).
The texts aren't in the repository; any edited English prose works (manuals, articles).
"""
import collections, json, os, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

def main():
    files = [os.path.abspath(a) for a in sys.argv[1:] if a != "-v"]
    if not files:
        sys.exit(__doc__)
    subprocess.run(["swift", "build", "--product", "grammar-eval-checks"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
    exe = subprocess.run(["swift", "build", "--show-bin-path"], cwd=ROOT, capture_output=True, text=True).stdout.strip()
    out = subprocess.run([os.path.join(exe, "grammar-eval-checks"), "--scan"] + files, cwd=ROOT, capture_output=True,
                         text=True, check=True).stdout
    found = collections.defaultdict(list)
    for r in map(json.loads, out.splitlines()):
        if "words" not in r:
            found[r["severity"]].append(r)
            continue
        counts = "  ".join(f"{s} {len(v)} ({1000 * len(v) / max(1, r['words']):.2f})" for s, v in sorted(found.items()))
        print(f"{os.path.basename(r['file'])}: {r['words']} words, findings (per 1,000 words): {counts or 'none'}")
        for severity, rows in sorted(found.items()):
            for x in rows if "-v" in sys.argv or severity == "error" else []:
                print(f"    {severity} {x['rule']}: {x['original']!r} -> {x['replacement']!r} in ...{x['context']}...")
        found.clear()

if __name__ == "__main__":
    main()
