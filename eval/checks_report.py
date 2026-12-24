#!/usr/bin/env python3
"""Scores the writing checks (GrammarChecks) on eval/checks/<id>/cases.jsonl.

Rules (inclusive, readability, citations, style-guide, skills): exact suggestions, precision and recall. No model.
`skills` runs every bundled Skill rule on its own cases (`eval/checks/skills/cases.jsonl`: `yes` pairs, `no` sentences);
`skills-held` (`heldout.jsonl`) and `skills-independent` (`independent.jsonl`: 204 errors by class and 134 correct
look-alikes) are whole sentences run through all packs, reported only: never edit them so that a rule passes.
LLM span checks (tone, fluency, clarity, academic, translate): detection on recorded replies
(eval/checks/<id>/replies.jsonl), plus the harder `advanced` dataset for the full AdvancedChecker prompt.
Reports precision/recall/F0.5. Record or refresh replies with a DeepSeek key:
    GRAMMAR_DEEPSEEK_KEY=sk-... python3 eval/checks_report.py --live
AI rate (ai_rate): human texts (native and non-native student writing) against machine texts. Offline: the local
signals on the written samples. --live: DeepSeek writes the "deepseek" texts and judges every text; AUROC and the
false-positive rate at the default threshold (50) for the local score, the judge and the blend.
Exits 1 when a rule check falls below precision 1.0 (a wrong suggestion) or recall 0.9, or when the local signals
flag a human text at the threshold.
"""
import json, os, subprocess, sys

THRESHOLD = 50

def auroc(pos, neg):
    """Probability that a random machine text scores above a random human one (ties count half)."""
    if not pos or not neg:
        return None
    wins = sum((p > n) + 0.5 * (p == n) for p in pos for n in neg)
    return wins / (len(pos) * len(neg))

def detector(r):
    rows = r["rows"]
    bad = False
    for key in ["local", "judge", "blend"]:
        have = [x for x in rows if key in x]
        if not have:
            continue
        ai = [x[key] for x in have if x["label"] == "ai"]
        hu = [x[key] for x in have if x["label"] == "human"]
        nn = [x[key] for x in have if x["group"] == "non-native"]
        fp = sum(v >= THRESHOLD for v in hu)
        a = auroc(ai, hu)
        print(f"{'ai_rate':<12} {key:<6} AUROC {a if a is None else f'{a:.2f}'}  false positives {fp}/{len(hu)} "
              f"(non-native {sum(v >= THRESHOLD for v in nn)}/{len(nn)})  detected {sum(v >= THRESHOLD for v in ai)}/{len(ai)}"
              f"  [{len(have)}/{r['cases']} texts]")
        if key == "local" and fp:
            bad = True
            for x in have:
                if x["label"] == "human" and x[key] >= THRESHOLD:
                    print(f"{'':<20}false positive {x['id']} ({x[key]})")
    if not any("judge" in x for x in rows):
        print(f"{'':<20}judge: no recorded replies (run with --live and a key)")
    return not bad

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

def main():
    live = "--live" in sys.argv
    subprocess.run(["swift", "build", "--product", "grammar-eval-checks"], cwd=ROOT, check=True,
                   stdout=subprocess.DEVNULL)
    exe = subprocess.run(["swift", "build", "--show-bin-path"], cwd=ROOT, capture_output=True, text=True).stdout.strip()
    cmd = [os.path.join(exe, "grammar-eval-checks"), os.path.join(ROOT, "eval/checks")] + (["--live"] if live else [])
    out = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, check=True).stdout
    ok = True
    print(f"{'check':<12} {'kind':<6} result")
    for line in out.splitlines():
        r = json.loads(line)
        if r["kind"] == "detector":
            ok &= detector(r)
        elif r["kind"] == "heldout":
            print(f"{r['check']:<12} rules  precision {r['precision']:.2f}  recall {r['recall']:.2f}  "
                  f"F0.5 {r['f05']:.2f}  (tp {r['tp']}, fp {r['fp']}, fn {r['fn']}) reported only")
            for m in r["misses"]:
                print(f"{'':<20}{m}")
        elif r["kind"] == "rules":
            good = r["precision"] >= 1.0 and r["recall"] >= 0.9
            ok &= good
            print(f"{r['check']:<12} rules  precision {r['precision']:.2f}  recall {r['recall']:.2f}  "
                  f"F0.5 {r.get('f05', 0):.2f}  "
                  f"(tp {r['tp']}, fp {r['fp']}, fn {r['fn']}) {'ok' if good else 'FAIL'}")
            for m in r["misses"]:
                print(f"{'':<20}{m}")
        else:
            if r["recorded"] == 0:
                print(f"{r['check']:<12} llm    {r['cases']} cases, no recorded replies (run with --live and a key)")
                continue
            print(f"{r['check']:<12} llm    P {r.get('precision', 0):.2f}  R {r.get('recall', 0):.2f}  "
                  f"F0.5 {r.get('f05', 0):.2f}  detected {r['detected']}/{r['flagged']}  false alarms "
                  f"{r['false_alarms']}/{r['clean']}  unparsed {r['unparsed']}  "
                  f"({r['recorded']}/{r['cases']} recorded)")
    sys.exit(0 if ok else 1)

if __name__ == "__main__":
    main()
