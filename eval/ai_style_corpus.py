#!/usr/bin/env python3
"""Cuts public texts into the pieces that `ai_style_fit.py` fits and measures on. Needs pyarrow.

    python3 eval/ai_style_corpus.py <data folder>      writes pieces.jsonl into it

The data isn't in the repository; no text of it is shipped. One folder per source (Hugging Face unless named):
  hape2/      browndw/human-ai-parallel-corpus-2 (MIT)                    fit: 6 genres, 8 instruct models
  raid/, raid2/   liamdugan/raid (MIT)                                    fit: older models, more human texts
  essays/     dim/essayforum_raw_writing_10k (MIT), zeyadusf/daigt (Apache-2.0)    fit, one half of essayforum: final2
              dropslop/ai-tells-student-essays (CC BY 4.0)                final2
  wasit/      wasitaigeneratedcom/ai-detector-benchmark-2026-09 (licence per row)
                                                                          half: dev, its openly licensed rows are fitted; half: final
  eli5/       AI answers mild-rgb (CC BY 4.0), human answers Pavithree/eli5    dev, never fitted
  web/        cccc-*.json.gz, gv.jsonl.gz, 360.jsonl.gz, pdr.jsonl.gz: common-pile (CC BY / BY-SA web pages and news before
              Nov 2022; the start of one file per crawl)                  four fifths of the web sites and Global Voices: fit; rest: final3
              college_new.csv Atharva1244/college_essays, pg.csv sgoel9/paul_graham_essays, ivy.part artfultom/human-essays,
              enron.jsonl LLM-PBE/enron-email (measured only)            final3
  textsight/  textsightai/ai-text-detection-benchmark-2026 (CC BY-SA 4.0) final
  aita/       AI (Apache-2.0), human anecdotes from AI2 Scruples          a third: final, a third: final2
  liang/      Weixin-Liang/ChatGPT-Detector-Bias, GitHub (MIT)            final: TOEFL, US school and college essays; the 70 human college
                                                                          essays are also fitted now

The split is by source text (sha256) and was fixed before any model was fitted. `final` was read once with the first model,
which marked 27% of the college essays and 10% of the Chinese learners' texts; that is why essays were added to the fit.
`final2` was set aside then and read once, with the second model. `final3` (human writing only) was set aside for the third,
after essays by good writers had been marked too often, and read once with the model that ships.
"""
import collections,csv,datetime,glob,hashlib,io,json,random,re,sys,zlib
import pyarrow.parquet as pq
if len(sys.argv)<2: sys.exit(__doc__)
csv.field_size_limit(10**9)
D=OUT=sys.argv[1]
h=lambda s:int(hashlib.sha256(('airate-2026:'+s).encode()).hexdigest()[:8],16)
def clean(t):
    t=t.replace('\r','')
    t=re.sub(r'```.*?```',' ',t,flags=re.S); t=re.sub(r'(?m)^\s*(#{1,6}\s+|[-*•]\s+|\d+\.\s+|>\s*)','',t); t=re.sub(r'\*\*|__|`|(?<!\w)\*(?=\w)|(?<=\w)\*(?!\w)','',t)
    return re.sub(r'[ \t]+',' ',re.sub(r'\[([^\]]+)\]\([^)]+\)',r'\1',t)).strip()
END=re.compile(r'(?<=[.!?])["”’\')]*\s+(?=["“‘\'(]?[A-Z0-9])|\n+')
def sents(t): return [s.strip() for s in END.split(t) if s and s.strip()]
B=[(10,24),(25,49),(50,99),(100,149),(150,299),(300,400)]
def pieces(key,t,want):
    ss=sents(t); n=[len(s.split()) for s in ss]
    if ss and not re.search(r'[.!?]["”’\')]*$',ss[-1]) and len(ss)>1: ss.pop(); n.pop()
    if len(ss)>2 and not re.match(r'["“‘\'(]?[A-Z0-9]',ss[0]): ss.pop(0); n.pop(0)
    r=random.Random(h(key))
    for b in want:
        lo,hi=B[b]; opts=[]
        for i in range(len(ss)):
            k=0
            for j in range(i,len(ss)):
                k+=n[j]
                if k>hi: break
                if k>=lo: opts.append((i,j+1,k))
        if opts:
            i,j,k=r.choice(opts); yield b,' '.join(ss[i:j]),k
def rows():
    # fit
    M=['Meta-Llama-3-70B-Instruct','Meta-Llama-3-8B-Instruct','claude-haiku-4-5-20251001','gemma-2-27b-it','gemma-2-9b-it','gpt-4o-2024-08-06','gpt-4o-mini-2024-07-18','gpt-5-mini-2025-08-07']
    for m in ['chunk_2']+M:
        for r in pq.read_table(f'{D}/hape2/hape2-text_{m}.parquet').to_pylist():
            src=r['doc_id'].split('@')[0]; k=h(src)
            if m!='chunk_2' and M[k%8]!=m and M[(k//8)%8]!=m: continue
            yield 'fit','hape2',src,int(m!='chunk_2'),src.split('_')[0],m if m!='chunk_2' else '',r['text']
    for f in glob.glob(D+'/raid/*-*.json'):
        for r in json.load(open(f)): yield 'fit','raid','raid-'+r['source_id'],int(r['model']!='human'),'raid-'+r['domain'],'' if r['model']=='human' else 'old-'+r['model'],r['generation']
    for p in sorted(glob.glob(D+'/raid2/*.json')):
        for r in json.load(open(p))['rows']:
            r=r['row']; yield 'fit','raid','raid-'+r['source_id'],0,'raid-'+r['domain'],'',r['generation']
    for l in open(D+'/eli5/dataset.jsonl'):
        r=json.loads(l)
        if r['label']=='ai' and h(r['q_id'])%4==0: yield 'dev','eli5',r['q_id'],1,'eli5',r.get('model') or r.get('generator') or '?',r['text']
    for f in sorted(glob.glob(D+'/wasit/rows-*.json')):
        for r in json.load(open(f)):
            if r['lang']!='en' or not r['text'] or r['label']=='ai_edited': continue
            src=str(r['source_original_id'] or r['id']); g=r['group'].split('/')[-1]
            if g=='learner': g='learner-cn' if 'CSEE' in r['source'] else 'learner-ellipse'
            v=(r['vendor'] or '') or re.split(r'[-0-9]',r['generator'] or 'unknown')[0]
            y={'human':0,'humanized':2}.get(r['label'],1)
            yield ('dev','final')[h(src)%2],'wasit',src,y,g,'' if y==0 else v,r['text']
    for n,g in (('ai_generated_2026-09-29','ts-ai'),('human_literature_publicdomain','ts-literature'),('human_pmc_ccby_nonanglophone','ts-pmc'),('human_wikipedia_pre2022','ts-wiki')):
        for l in open(f'{D}/textsight/{n}.jsonl'):
            r=json.loads(l); yield 'final','textsight',r['id'],int(r['label']=='ai'),g,'ts-'+r['source'] if r['label']=='ai' else '',r['text']
    want=set()
    for l in open(D+'/aita/dataset.jsonl'):
        r=json.loads(l)
        if h(r['q_id'])%3: continue
        want.add(r['q_id'])
        if r['label']=='ai': yield 'final','aita',r['q_id'],1,'aita',r['generator'],r['text']
    for f in glob.glob(D+'/aita/x/anecdotes/*.jsonl'):
        for l in open(f):
            r=json.loads(l)
            if r['post_id'] in want: yield 'final','aita',r['post_id'],0,'aita','',r['text']
    for n,y,g,fam in (('Human_Data_TOEFL_real_91',0,'toefl-cn',''),('Human_Data_HewlettStudentEssay_real_88',0,'school-us',''),('Human_Data_CollegeEssay_real_70',0,'college-us',''),('Human_Data_CS224N_real_145',0,'cs-reports',''),
        ('GPT_Data_CS224N_gpt3_145',1,'cs-reports','gpt-3.5'),('GPT_Data_CollegeEssay_gpt3_31',1,'college-us','gpt-3.5')):
        for i,r in enumerate(json.load(open(f'{D}/liang/Data_and_Results_{n}_data.json'))): yield 'final','liang',f'{g}-{i}',y,g,fam,r['document']
norm=lambda s:re.sub(r'\W+',' ',s.lower()).strip()[:60]
known=set()
for p in glob.glob(D+'/wasit/rows-*.json'):
    for r in json.load(open(p)):
        if r['text'] and r['lang']=='en': known.update(norm(x) for x in sents(clean(r['text'])))
for p in glob.glob(D+'/liang/*Human*real*data.json'):
    for r in json.load(open(p)): known.update(norm(x) for x in sents(clean(r['document'])))
def essays():
    for r in pq.read_table(D+'/essays/essayforum.parquet').to_pylist():
        if r['position'] or not r['date']: continue
        if datetime.datetime.strptime(r['date'],'%b %d, %Y')>datetime.datetime(2022,10,31): continue
        t=clean(r['message']); t='\n'.join(t.split('\n')[1:]); k=h(r['url']+r['date'])
        if k%2==0: yield 'fit','essayforum',r['url']+t[:20],0,'ef','',t
        elif k%10==1: yield 'final2','essayforum',r['url']+t[:20],0,'ef','',t
    for i,r in enumerate(pq.read_table(D+'/essays/daigt.parquet').to_pylist()):
        if h(r['text'][:200])%5<(2 if r['generated'] else 1): yield 'fit','daigt',f'd{i}',int(r['generated']),'us-essay','daigt' if r['generated'] else '',clean(r['text'])
    for r in csv.DictReader(open(D+'/essays/dropslop.csv')): yield 'final2','dropslop',r['id'],1,'us-essay',r['model'],clean(r['text'])
    want=set()
    for l in open(D+'/aita/dataset.jsonl'):
        r=json.loads(l)
        if h(r['q_id'])%3!=1: continue
        want.add(r['q_id'])
        if r['label']=='ai': yield 'final2','aita',r['q_id'],1,'aita',r['generator'],clean(r['text'])
    for f in glob.glob(D+'/aita/x/anecdotes/*.jsonl'):
        for l in open(f):
            r=json.loads(l)
            if r['post_id'] in want: yield 'final2','aita',r['post_id'],0,'aita','',clean(r['text'])
SM=set("the of and a to in is was it for on with as that at by this be from are or an not but his her he she they we you i their its which have has had were been will would can could do if when who what there them my your our me us so than then no all any some about into over also more most out up only".split())
def gz(p):
    d=zlib.decompressobj(31); b=b''
    with open(p,'rb') as f:
        while (c:=f.read(1<<20)):
            try:
                while c:
                    b+=d.decompress(c); c=d.unused_data
                    if c: d=zlib.decompressobj(31)
            except zlib.error: break
            *ls,b=b.split(b'\n')
            for l in ls:
                try: yield json.loads(l)
                except Exception: pass
def prose(t):
    out=[]
    for p in t.split('\n'):
        w=p.split()
        if len(w)<35 or not re.search(r'[.!?]["”’)]*$',p.strip()): continue
        lw=[x.strip('.,;:!?"“”’()').lower() for x in w]
        if sum(x in SM for x in lw)<.33*len(w) or re.search(r'https?:|\||cookie|copyright|©|licen[sc]e',p,re.I): continue
        out.append(p.strip())
    return '\n'.join(out)
I={"i","my","me","myself","i'm","i've","i’m","i’ve","i'd","i’d"}
def group(t,full):
    w=re.findall(r"[a-z’']+",t.lower()); r=sum(x in I for x in w)/max(1,len(w))
    if re.search(r'(?m)^\s*Dear\b',full) and re.search(r'(?i)\b(sincerely|regards|yours)\b',full): return 'web-letter'
    return 'web-personal' if r>=.03 else 'web-prose'
def cccc(c):
    out=[]; per=collections.Counter()
    for r in gz(f'{D}/web/cccc-{c}.json.gz'):
        t=prose(r['text']); n=len(t.split())
        if n<150: continue
        site=(r['metadata'].get('url') or '').split('/')[0]
        g=group(t,r["text"])
        if per[site,g]>=(4 if g=="web-prose" else 20): continue
        per[site,g]+=1; out.append(('cccc-'+c,site,r['created'][:4],g,t))
    return out
def when(s):
    m=re.search(r'(20\d\d)',s or ''); return int(m[1]) if m else 0
def webdocs():
    for c in ('2019-39','2020-34','2021-17'): yield from cccc(c)
    for n in ('gv','360'):
        for r in gz(f'{D}/web/{n}.jsonl.gz'):
            y=when(r['metadata'].get('url')) if n=='gv' else when(r['created']); t=prose(r['text'])
            if (2004<y<=2021 or (n=='360' and y==2022 and not re.search('November|December',r['created']))) and len(t.split())>=150: yield n,r['metadata']['url'],str(y),n,t
    for r in gz(D+'/web/pdr.jsonl.gz'):
        if 2000<when(r['date'])<=2021: yield 'pdr',r['id'],r['date'],'pdr-essays',prose(r['text'])
    for i,r in enumerate(csv.DictReader(open(D+'/web/pg.csv'))): yield 'pg',str(i),r['date'],'pg-essays',r['text']
    for i,r in enumerate(csv.DictReader(open(D+'/web/college_new.csv'))): yield 'college-new',str(i),'','college-new',r['Essay']
    n=0
    for l in open(D+'/web/enron.jsonl',errors='ignore'):
        try: t=json.loads(l)['text']
        except Exception: continue
        yield 'enron',str(n),'','enron-raw',t; n+=1
liang=[clean(r['document']) for r in json.load(open(D+'/liang/Data_and_Results_Human_Data_CollegeEssay_real_70_data.json'))]
known2={norm(x) for t in liang for x in sents(t) if len(x)>40}
def mail(t):
    t=re.split(r'(?m)^\s*(?:-{3,}|From:|To:|cc:|.*\bon \d\d/\d\d/\d{4}|.{0,80}<\S{1,60}@)',t[:6000])[0]
    ps=[' '.join(p.split()) for p in re.split(r'\n\s*\n',t)]
    return '\n'.join(p for p in ps if len(p.split())>=12 and re.search(r'[.!?]$',p))
def third():
    for i,t in enumerate(liang): yield 'fit','college',f'c{i}','college-us',t
    for d in webdocs():
        n,site,when,g,t=d
        if n.startswith('cccc'): yield ('final3' if h(site)%5==0 else 'fit'),'web',site+t[:30],g,clean(t)
        elif n=='gv':
            if h(site)%4==0: yield 'fit','web',site,'web-news',clean(t)
        elif n=='enron':
            if h(site)%6==0: yield 'final3','enron',f'{site}',"enron-mail",clean(mail(t))
        elif n=='college-new':
            if not any(norm(x) in known2 for x in sents(clean(t)) if len(x)>40): yield 'final3',n,site,'college-new',clean(t)
        else: yield 'final3',n,site,g,clean(t)
    s=open(D+'/web/ivy.part',errors='ignore').read(); s=s[s.index('\n"\n')+3:] if '\n"\n' in s else s[s.index('"\n')+2:]
    for i,r in enumerate(csv.reader(io.StringIO(s))):
        if len(r)==2 and len(r[1])>1500 and i<4000 and h(str(i))%4==0:
            t='\n'.join(p for p in clean(r[1]).split('\n') if len(p.split())>=35 and re.search(r'[.!?]["”)]*$',p.strip())); yield 'final3','ivy',f'i{i}','ivy-academic',re.sub(r'\s*\([^()]*\d{4}[^()]*\)','',t)
seen=set(); out=[]; c=collections.Counter()
for part,corpus,src,y,g,fam,t in rows():
    if not t: continue
    t=clean(t); k=t[:300].lower()
    if k in seen: continue
    seen.add(k)
    key=f'{corpus}:{src}:{fam}:{y}:{len(seen)}'; rr=random.Random(h(key))
    want=range(6) if part!='fit' else sorted(rr.sample(range(4),1)+rr.sample([4,5],1))
    for b,p,n in pieces(key,t,want):
        out.append(dict(id=f'{key}#{b}',part=part,corpus=corpus,src=f'{corpus}:{src}',y=y,g=g,fam=fam,b=b,n=n,text=p)); c[part,y,b]+=1
ids={r['src'].split(':')[1] for r in out if r['corpus']=='eli5'}
for l in open(D+'/eli5/human.jsonl'):
    r=json.loads(l)
    if r['q_id'] in ids:
        for b,p,n in pieces('eli5h:'+r['q_id'],clean(r['text']),range(6)):
            out.append(dict(id=f"eli5:{r['q_id']}::0#{b}",part='dev',corpus='eli5',src='eli5:'+r['q_id'],y=0,g='eli5',fam='',b=b,n=n,text=p))
OK=('CC-BY-4.0','MIT','public domain','Open Parliament','UN General','Apache','BSD','PSF')
lic={}
for f in glob.glob(D+'/wasit/rows-*.json'):
    for r in json.load(open(f)): lic['wasit:'+str(r['source_original_id'] or r['id'])]=any((r['text_license'] or '').startswith(k) for k in OK)
for r in out: r['open']=lic.get(r['src'],False)
seen=set()
for part,corpus,src,y,g,fam,t in essays():
    k=t[:200].lower()
    if k in seen or (part=='fit' and any(norm(x) in known and len(norm(x))>30 for x in sents(t))): continue
    seen.add(k); key=f'{corpus}:{src}:{y}'; rr=random.Random(h(key))
    for b,p,n in pieces(key,t,range(6) if part!='fit' else sorted(rr.sample(range(4),1)+rr.sample([4,5],1))):
        out.append(dict(id=f'{key}#{b}',part=part,corpus=corpus,src=f'{corpus}:{src}',y=y,g=g,fam=fam,b=b,n=n,text=p,open=True))
seen=set()
for part,corpus,src,g,t in third():
    t=t[:12000].rsplit('\n',1)[0] if len(t)>12000 else t; k=t[:200].lower()
    if k in seen or not t: continue
    seen.add(k); key=f'{corpus}:{src}'; rr=random.Random(h(key))
    for b,p,n in pieces(key,t,range(6) if part!='fit' or corpus=='college' else sorted(rr.sample(range(4),1)+rr.sample([4,5],1))):
        out.append(dict(id=f'{key}#{b}',part=part,corpus=corpus,src=f'{corpus}:{src}',y=0,g=g,fam='',b=b,n=n,text=p,open=True))
with open(OUT+'/pieces.jsonl','w') as f:
    for r in out: f.write(json.dumps(r,ensure_ascii=False)+'\n')
print(collections.Counter((r['part'],r['y']) for r in out))
