#!/usr/bin/env python3
"""Makes the bundled word lists (GrammarChecks/Resources/WordLists) from the published files.

    python3 Scripts/make-word-lists.py <folder with the downloaded files>

Sources and licences: GrammarChecks/Resources/WordLists/README.md. Only single words are kept; "colour/color" becomes
two entries; a word with several meanings keeps its lowest level, and A1 counts as A2.
"""
import csv, os, re, sys

OUT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                   "Packages/Checks/Sources/GrammarChecks/Resources/WordLists")

def levels(path):
    best = {}
    with open(path, encoding="utf-8-sig") as f:
        for row in csv.DictReader(f):
            level = max(row["CEFR"].strip(), "A2")
            for w in row["headword"].split("/"):
                w = w.strip().lower().replace("’", "'")
                if re.fullmatch(r"[^\W\d_]+(?:['-][^\W\d_]+)*", w) and len(w) > 1:
                    best[w] = min(level, best.get(w, level))
    return best

def write(name, lines):
    with open(os.path.join(OUT, name), "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")
    print(name, len(lines))

def main():
    folder = sys.argv[1]
    for source, name in (("cefrj-vocabulary-profile-1.5.csv", "cefrj.txt"),
                         ("octanove-vocabulary-profile-c1c2-1.0.csv", "octanove.txt")):
        write(name, [f"{w} {l}" for w, l in sorted(levels(os.path.join(folder, source)).items())])
    # A second table under the headwords has notes in another encoding: only plain words are kept.
    raw = open(os.path.join(folder, "NAWL_12_lemmatized_for_research.csv"), encoding="latin-1").read()
    rows = [[c.strip().lower() for c in line.split(",")] for line in raw.splitlines()]
    write("nawl.txt", sorted({r[0] for r in rows if re.fullmatch(r"[a-z-]{2,}", r[0])}))

if __name__ == "__main__":
    main()
