#!/usr/bin/env python3
"""Fits and measures the local AI-style model (GrammarChecks/Resources/AIStyle/model.json). Needs numpy and scipy.

    python3 eval/ai_style_fit.py <data folder>             scores the model in the repository on every part
    python3 eval/ai_style_fit.py <data folder> --write     fits it again first (about eight minutes) and writes it

`pieces.jsonl` in the data folder comes from `ai_style_corpus.py`. Tokens and measurements come from the app's own code.
The model is a ridge logistic regression over words, word pairs (log count / sqrt length) and `AIStyleFeatures`. The two
limits are base + slope / sqrt(words): the 98% and 99.8% quantiles of human texts scored by models that had not seen their
source, every kind of text counting by the square root of its size, and then raised until no kind of human text has more than
4.5% “some” or 0.8% “strong”. Refit after a change to `AIStyleFeatures`.
"""
import collections as c, json, multiprocessing as mp, os, subprocess, sys, zlib
import numpy as np, scipy.sparse as sp
from scipy.optimize import minimize
from scipy.stats import rankdata

if len(sys.argv) < 2: sys.exit(__doc__)
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
D = os.path.abspath(sys.argv[1])
MODEL = ROOT + "/Packages/Checks/Sources/GrammarChecks/Resources/AIStyle/model.json"
NAMES = ["wordLength", "longWords", "variety", "singleWords", "sentenceLength", "sentenceVariation", "shortestSentence",
         "longestSentence", "functionWords", "commas", "ingTails", "pairs"]
BUCKETS = ["<25", "25-49", "50-99", "100-149", "150-299", "300+"]
C, OWN, KEEP = 300.0, 3.0, 6000     # regularisation, weight of the open wasit rows, terms kept: chosen on dev


def features():
    build = ["swift", "build", "-c", "release", "--product", "grammar-eval-checks"]
    subprocess.run(build, cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
    exe = subprocess.run(build[:4] + ["--show-bin-path"], cwd=ROOT, capture_output=True, text=True).stdout.strip()
    out = subprocess.run([exe + "/grammar-eval-checks", "--ai-features", D + "/pieces.jsonl"], capture_output=True, text=True, check=True)
    return [json.loads(l) for l in out.stdout.splitlines()[1:]]


def grams(row):
    t = row["tokens"]; n = c.Counter(t); n.update(a + " " + b for a, b in zip(["^"] + t, t)); return n, len(t)
def matrix(G, idx, V, Z):
    r, k, d = [], [], []
    for a, i in enumerate(idx):
        n, size = G[i]; s = size ** -0.5
        for w, x in n.items():
            j = V.get(w)
            if j is not None: r.append(a); k.append(j); d.append(np.log1p(x) * s)
    return sp.hstack([sp.csr_matrix((np.array(d, np.float32), (r, k)), shape=(len(idx), len(V))), sp.csr_matrix(Z[idx] * 0.1)]).tocsr()
def solve(X, t, w):
    sc = 1 / np.maximum(np.sqrt(np.asarray(X.multiply(X).mean(0)).ravel()), 0.02); X = X @ sp.diags(sc); XT = X.T.tocsr(); n = len(t)
    def f(v):
        m = t * (X @ v[:-1] + v[-1]); e = -w * t / (1 + np.exp(m)) / n
        return (w * np.logaddexp(0, -m)).sum() / n + 0.5 / C * (v[:-1] ** 2).sum(), np.append(XT @ e + v[:-1] / C, e.sum())
    v = minimize(f, np.zeros(X.shape[1] + 1), jac=True, method="L-BFGS-B", options=dict(maxiter=120)).x
    return v[:-1] * sc, v[-1]
def fit(D, idx):
    G, Z, y, g, fam, own = D
    key = [(g[i], fam[i]) for i in idx]; n = c.Counter(key); yy = y[idx]
    w = np.array([n[k] ** -0.5 * (0.4 if k[1].startswith("old-") else 1) * (OWN if own[i] else 1) for k, i in zip(key, idx)])
    for l in (0, 1): w[yy == l] *= 0.5 / w[yy == l].sum()
    w *= len(idx)
    df, groups = c.Counter(), c.defaultdict(set)
    for i in idx: df.update(G[i][0].keys())
    ok = {t for t, k in df.items() if k >= 30}
    for i in idx:
        for t in ok & G[i][0].keys(): groups[t].add(g[i])
    V = {t: j for j, t in enumerate(sorted(t for t in ok if len(groups[t]) >= 5))}
    X = matrix(G, idx, V, Z); co, _ = solve(X, 2.0 * yy - 1, w)
    size = np.abs(co[:len(V)]) * np.sqrt(np.asarray(X.multiply(X).mean(0)).ravel())[:len(V)]
    top = set(np.argsort(-size)[:KEEP]); V = {t: j for j, t in enumerate(t for t, k in V.items() if k in top)}
    co, b = solve(matrix(G, idx, V, Z), 2.0 * yy - 1, w)
    return V, co, b
def score(D, idx, m): return matrix(D[0], idx, m[0], D[1]) @ m[1] + m[2]
def auc(h, a): r = rankdata(np.concatenate([h, a])); return (r[len(h):].sum() - len(a) * (len(a) + 1) / 2) / (len(h) * len(a))
def tpr(h, a, f): return (a > np.sort(h)[::-1][int(f * len(h))]).mean()
def job(a): tr, te = a; return score(DATA, te, fit(DATA, tr))


def limit(s, n, kind, q, most, words=0):
    """base and slope of the q quantile (weighted pinball loss), raised until no kind of human text has more than `most`."""
    count = c.Counter(kind); w = np.array([count[k] ** -0.5 for k in kind]); w /= w.sum(); x = np.maximum(3, n) ** -0.5
    loss = lambda p: (w * np.where(s > p[0] + p[1] * x, q * (s - p[0] - p[1] * x), (1 - q) * (p[0] + p[1] * x - s))).sum()
    runs = (minimize(loss, p, method="Nelder-Mead", options=dict(maxiter=4000, xatol=1e-4, fatol=1e-9)) for p in ([1, 5], [2, 10], [0, 15]))
    a = min(runs, key=lambda r: r.fun).x
    over, long = s - a[0] - a[1] * x, n >= words
    up = max(np.quantile(over[long & (kind == k)], 1 - most) for k in count if (long & (kind == k)).sum() >= 150)
    return dict(base=round(float(a[0] + max(0, up)), 4), slope=round(float(a[1]), 4))


def refit(rows, F):
    global DATA
    keep = [i for i, r in enumerate(rows) if not r["part"].startswith("final") and "tokens" in F[i]]
    R = [rows[i] for i in keep]; col = lambda k: np.array([r[k] for r in R])
    y, g, fam, corpus, isfit = col("y"), col("g"), col("fam"), col("corpus"), col("part") == "fit"
    own = ~isfit & (corpus == "wasit") & col("open") & (y < 2) | (g == "college-us") & isfit    # these count OWN times
    with mp.get_context("fork").Pool(4) as p: G = p.map(grams, [F[i] for i in keep], chunksize=1000)
    Z = np.array([F[i]["features"] for i in keep]); mu, sd = Z[isfit].mean(0), Z[isfit].std(0)
    DATA = (G, np.clip((Z - mu) / sd, -3, 3).astype(np.float32), y, g, fam, own)
    train = np.where(isfit | own)[0]
    fold = np.array([zlib.crc32((a if t == 0 else b).encode()) % 2 for a, b, t in zip(g, fam, y)])
    src = np.array([zlib.crc32(r["src"].encode()) % 4 for r in R])
    jobs = [(train, np.where(corpus == "eli5")[0])]
    jobs += [(np.where(isfit | own & (fold != k))[0], np.where((corpus == "wasit") & (fold == k))[0]) for k in (0, 1)]
    jobs += [(np.where(own & ~isfit | isfit & (src != k))[0], np.where(isfit & (src == k))[0]) for k in range(4)]
    s = np.full(len(R), np.nan)
    with mp.get_context("fork").Pool(4) as p:
        whole = p.apply_async(fit, (DATA, train))
        for (_, e), o in zip(jobs, p.map(job, jobs, chunksize=1)): s[e] = o
        V, co, bias = whole.get()
    H = y == 0; n = np.array([F[i]["measured"] for i in keep]); kind = np.array([("w:" if a == "wasit" else "") + b for a, b in zip(corpus[H], g[H])])
    r = lambda x: round(float(x), 4); W = co[len(V):] * 0.1
    terms = {t: int(round(co[j] * 1000)) for t, j in V.items()}
    model = dict(bias=r(bias), some=limit(s[H], n[H], kind, .98, .045), strong=limit(s[H], n[H], kind, .998, .008, 50), terms={t: v for t, v in terms.items() if v},
                 features={k: dict(weight=r(W[i]), mean=r(mu[i]), sd=r(sd[i])) for i, k in enumerate(NAMES)})
    with open(MODEL, "w") as f:
        f.write(json.dumps(model, ensure_ascii=False, separators=(",", ":"), sort_keys=True).replace('"terms":{', '"terms":{\n') + "\n")


def report(rows, F):
    s = np.array([f["local"] for f in F], float); col = lambda k: np.array([r[k] for r in rows])
    y, b, part, corpus, g = col("y"), col("b"), col("part"), col("corpus"), col("g")
    def line(name, m):
        h, a = s[m & (y == 0)], s[m & (y == 1)]
        if len(h) and len(a):
            print(f"  {name:<10} {len(h):>6} human {len(a):>6} AI   AUROC {auc(h, a):.3f}   found at 1% / 5% false alarms: "
                  f"{100 * tpr(h, a, .01):.0f}% / {100 * tpr(h, a, .05):.0f}%")
    for p in ("dev", "final", "final2", "final3"):
        m = part == p; print(p)
        for k, name in enumerate(BUCKETS): line(name, m & (b == k))
        for x in sorted(set(corpus[m])): line(x, m & (corpus == x))
        print("  human texts from 30 (some) and from 65 (strong)")
        for x in ["all"] + sorted(set(g[m & (y == 0)])):
            v = s[m & (y == 0) & ((g == x) | (x == "all"))]
            print(f"    {x:<18} {len(v):>6}   {100 * (v >= 30).mean():5.1f}%  {100 * (v >= 65).mean():5.1f}%")


if __name__ == "__main__":
    rows = [json.loads(l) for l in open(D + "/pieces.jsonl")]
    F = features()
    if "--write" in sys.argv:
        refit(rows, F); F = features()
    report(rows, F)
