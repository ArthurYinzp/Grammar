#!/usr/bin/env python3
"""Fits and measures the local AI-style model (GrammarChecks/Resources/AIStyle/model.json). Needs numpy.

    python3 eval/ai_style_fit.py <data folder> [--write]

The data isn't in the repository. In <data folder> (JSON as the Hugging Face dataset viewer returns it, or JSONL):
  wasit/rows-*.json    wasitaigeneratedcom/ai-detector-benchmark-2026-09 (mixed licences per row; made by a detector vendor)
  raid/<model>-<domain>.json    liamdugan/raid (MIT), no attack, greedy; raid2/*.json: more human texts, never fitted
  textsight/*.jsonl    textsightai/ai-text-detection-benchmark-2026 (CC BY-SA 4.0)

Whole genres (Chinese learners, Wikipedia, biomedical papers, news) and model families (Google, DeepSeek, xAI, textsight's
five) are held out. The measurements come from the app's own code. `some` and `strong` were set by hand on all human texts
together, held-out ones included, after the first threshold gave 4.9% false alarms on biomedical papers; raid2 is the
check made afterwards.
"""
import collections as c, glob, json, os, re, subprocess, sys
import numpy as np

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
D = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else sys.exit(__doc__)
MODEL = os.path.join(ROOT, "Packages/Checks/Sources/GrammarChecks/Resources/AIStyle/model.json")
SOME, STRONG = 2.5, 5.0
out = []
def clean(t):
    t=re.sub(r'```.*?```',' ',t,flags=re.S); t=re.sub(r'(?m)^\s*(#{1,6}\s+|[-*•]\s+|\d+\.\s+|>\s*)','',t); t=re.sub(r'\*\*|__|`|(?<!\w)\*(?=\w)|(?<=\w)\*(?!\w)','',t)
    t=re.sub(r'\[([^\]]+)\]\([^)]+\)',r'\1',t); t=re.sub(r'[ \t]+',' ',t); w=t.split(' ')
    return ' '.join(w[:350]).strip()
def add(i,l,g,t,src,fam=''):
    t=clean(t)
    if len(t.split())>=50: out.append(dict(id=i,label=l,group=g,text=t,src=src,fam=fam))
for f in sorted(glob.glob(D+'/wasit/rows-*.json')):
    for r in json.load(open(f)):
        if r['lang']!='en' or not r['text'] or r['label']=='ai_edited': continue
        g=r['group'].split('/')[-1] if r['label']=='human' else r['group']
        if g=='learner': g='learner-cn' if 'CSEE' in r['source'] else 'learner-ellipse'
        v=(r['vendor'] or '') or re.split(r'[-0-9]',r['generator'] or 'unknown')[0]
        add('w:'+r['id'],0 if r['label']=='human' else (2 if r['label']=='humanized' else 1),g,r['text'],r['source_original_id'] or r['id'],v)
for f in glob.glob(D+'/raid/*-*.json'):
    for r in json.load(open(f)):
        t=r['generation']; d=r['domain']
        add('r:'+r['id'],int(r['model']!='human'),'raid-'+d,t,r['source_id'],'old-'+r['model'])
for n,g in (('ai_generated_2026-09-29','ts-ai'),('human_literature_publicdomain','ts-literature'),('human_pmc_ccby_nonanglophone','ts-pmc'),('human_wikipedia_pre2022','ts-wiki')):
    for l in open(f'{D}/textsight/{n}.jsonl'):
        r=json.loads(l); add('t:'+r['id'],int(r['label']=='ai'),g,r['text'],str(r.get('pmc_id') or r.get('attribution') or r['id'])[:80],'ts-'+r['source'] if r['label']=='ai' else '')
with open(D+'/all.jsonl','w') as f:
    for r in out: f.write(json.dumps(r,ensure_ascii=False)+'\n')

fresh = {r["src"] for r in out}
for p in sorted(glob.glob(D + "/raid2/*.json")):
    for r in json.load(open(p))["rows"]:
        r = r["row"]
        if r["source_id"] not in fresh:
            fresh.add(r["source_id"]); add("f:" + r["id"], 3, "fresh-" + r["domain"], r["generation"], r["source_id"])
with open(D + "/all.jsonl", "w") as f:
    f.write("\n".join(json.dumps(r, ensure_ascii=False) for r in out) + "\n")

subprocess.run(["swift", "build", "--product", "grammar-eval-checks"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
exe = subprocess.run(["swift", "build", "--show-bin-path"], cwd=ROOT, capture_output=True, text=True).stdout.strip()
F = [json.loads(l) for l in subprocess.run([exe + "/grammar-eval-checks", "--ai-features", D + "/all.jsonl"],
                                           capture_output=True, text=True, check=True).stdout.splitlines()]
names = F[0]["names"]; F = {r["id"]: r for r in F[1:]}
R = [r for r in out if F[r["id"]]["features"]]   # nothing measured: too little running prose
X = np.array([F[r["id"]]["features"] for r in R]); y = np.array([r["label"] for r in R])
APP = np.array([F[r["id"]]["local"] for r in R])
g = np.array([r["group"] for r in R]); fam = np.array([r["fam"] for r in R])
# What may raise the score (1) and what may lower it (-1); None: either.
SIGN = dict(variety=1, sentenceVariation=-1, ingTails=1, pairs=1, stockWords=1, commonAIWords=1, commas=None, functionWords=-1)
lo = np.array([-np.inf if SIGN[n] in (-1, None) else 0.0 for n in names])
hi = np.array([np.inf if SIGN[n] in (1, None) else 0.0 for n in names])

def weights(idx):
    w=np.zeros(len(idx)); yy=y[idx]
    keys=[(g[i] if y[i]==0 else ('A',fam[i])) for i in idx]
    n=c.Counter(map(str,keys)); 
    for k,i in enumerate(idx):
        w[k]=1/np.sqrt(n[str(keys[k])])*(0.35 if fam[i].startswith('old-') else 1)*(0.3 if g[i]=='ts-literature' else 1)
    for l in (0,1): w[yy==l]*=0.5/w[yy==l].sum()
    return w
def fit(idx,l2=0.003):
    lim=np.percentile(X[idx],99,axis=0)+1e-9; A=np.minimum(X[idx],lim); mu=A.mean(0); sd=A.std(0)+1e-9; Z=(A-mu)/sd; w=weights(idx); t=y[idx].astype(float)
    b=np.zeros(Z.shape[1]); a=0.; vb=b.copy(); va=0.; lr=1.0
    for k in range(1500):
        p=1/(1+np.exp(-(Z@vb+va))); e=w*(p-t); nb=np.clip(vb-lr*(Z.T@e+l2*vb),lo,hi); na=va-lr*e.sum(); m=k/(k+3); vb=nb+m*(nb-b); va=na+m*(na-a); b,a=nb,na
    return dict(lim=lim,mu=mu,sd=sd,b=b,a=a)
def score(m,x): return (np.minimum(x,m['lim'])-m['mu'])/m['sd']@m['b']+m['a']
def auc(h,a):
    s=np.concatenate([h,a]); o=s.argsort(kind='mergesort'); r=np.empty(len(s)); r[o]=np.arange(1,len(s)+1)
    _,inv,n=np.unique(s,return_inverse=True,return_counts=True); r=(np.bincount(inv,r)/n)[inv]; return (r[len(h):].sum()-len(a)*(len(a)+1)/2)/(len(h)*len(a))
def tpr(h,a,f=0.01):
    t=np.sort(h)[::-1][int(np.floor(f*len(h)))]; return (a>t).mean(),t
def wilson(k,n):
    z=1.96;p=k/n;d=1+z*z/n;m=(p+z*z/2/n)/d;h=z*np.sqrt(p*(1-p)/n+z*z/4/n/n)/d; return f'{100*k/n:.1f}% ({k}/{n}, {100*max(0,m-h):.1f}-{100*(m+h):.1f})'
TESTH=['learner-cn','ts-wiki','ts-pmc','raid-news']; TESTF=['Google','DeepSeek','xAI']
test=np.array([(y[i]==0 and g[i] in TESTH) or (y[i]==1 and (g[i] in('raid-news','ts-ai') or fam[i] in TESTF)) for i in range(len(R))]); dev=(y<2)&~test

d = np.where(dev)[0]; m = fit(d); s = score(m, X)
for held in sorted(set(g[d][y[d] == 0])):          # out-of-genre scores for the human texts that were fitted on
    mm = fit(np.array([i for i in d if g[i] != held])); k = [i for i in d if y[i] == 0 and g[i] == held]; s[k] = score(mm, X[k])
for held in sorted(set(fam[d][y[d] == 1])):
    mm = fit(np.array([i for i in d if fam[i] != held])); k = [i for i in d if y[i] == 1 and fam[i] == held]; s[k] = score(mm, X[k])
old = np.char.startswith(fam, "old-")
H, A = np.where(test & (y == 0))[0], np.where(test & (y == 1) & ~old)[0]
print("held out: AUROC against current models %.3f, against 2023 models %.3f" % (auc(s[H], s[A]), auc(s[H], s[test & (y == 1) & old])))
print("detected at 1%% false alarms: %.1f%% of %d" % (100 * tpr(s[H], s[A])[0], len(A)))
def row(label, k):
    if len(k):
        print("  %-28s some %-26s strong %-24s app now: >=30 %d, >=65 %d" % (label, wilson((s[k] >= SOME).sum(), len(k)),
              wilson((s[k] >= STRONG).sum(), len(k)), (APP[k] >= 30).sum(), (APP[k] >= 65).sum()))
for label, k in (("human", 0), ("AI", 1), ("AI through a humanizer", 2), ("fresh human", 3)):
    print(label); idx = np.where(y == k)[0]
    row("all", idx if k != 1 else idx[~old[idx]])
    for G in sorted(set(g[idx] if k != 1 else fam[idx])): row(G, idx[(g[idx] if k != 1 else fam[idx]) == G])
if "--write" in sys.argv:
    feats = {n: dict(weight=round(float(m["b"][i]), 4), mean=round(float(m["mu"][i]), 4), sd=round(float(m["sd"][i]), 4),
                     cap=round(float(m["lim"][i]), 4)) for i, n in enumerate(names)}
    json.dump(dict(features=feats, bias=round(float(m["a"]), 4), some=SOME, strong=STRONG), open(MODEL, "w"), indent=2)
    print("wrote", MODEL)
