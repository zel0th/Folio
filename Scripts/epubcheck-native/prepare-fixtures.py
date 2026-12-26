from pathlib import Path
import zipfile, random, shutil, json, hashlib, sys
root=Path('upstream-epubcheck/src/test/resources')
# A fresh staging directory has no fixture output directory yet.
Path('fixtures').mkdir(exist_ok=True)
cases=[]
dirs=sorted(p.parent for p in root.rglob('mimetype') if (p.parent/'META-INF/container.xml').is_file())
for d in dirs:
    rel=str(d.relative_to(root))
    files=sorted(f for f in d.rglob('*') if f.is_file() and not f.is_symlink())
    if any(f.stat().st_size > 16*1024*1024 for f in files) or sum(f.stat().st_size for f in files)>32*1024*1024:
        continue
    # avoid stress resources and network fetch scenarios; only local upstream samples
    if rel.startswith('stress/') or 'external-identifiers' in rel or 'remote-resource' in rel: continue
    n=hashlib.sha256(rel.encode()).hexdigest()[:10]+'-'+d.name+'.epub'
    dest=Path('fixtures')/n
    with zipfile.ZipFile(dest,'w') as z:
        z.write(d/'mimetype','mimetype',compress_type=zipfile.ZIP_STORED)
        for f in files:
            if f!=d/'mimetype': z.write(f,str(f.relative_to(d)),compress_type=zipfile.ZIP_DEFLATED)
    cases.append({'file':str(dest),'source':rel,'group':'/'.join(rel.split('/')[:2])})
for p in sorted(root.rglob('*.epub')):
    rel=str(p.relative_to(root))
    if p.stat().st_size>32*1024*1024: continue
    dest=Path('fixtures')/(hashlib.sha256(rel.encode()).hexdigest()[:10]+'-'+p.name)
    shutil.copyfile(p,dest)
    cases.append({'file':str(dest),'source':rel,'group':'direct/'+rel.split('/')[0]})
for p in sorted(Path(sys.argv[1]).glob('*.epub')):
    dest=Path('fixtures')/p.name; shutil.copyfile(p,dest)
    cases.append({'file':str(dest),'source':'folio-local/'+p.name,'group':'folio'})
# Trace all fixture groups, include valid/error pairs across families and direct EPUBs.
rng=random.Random(1729); groups={}
for c in cases: groups.setdefault(c['group'],[]).append(c)
train=[]; hold=[]
for key, vals in sorted(groups.items()):
    rng.shuffle(vals)
    if key.startswith('direct/') or key=='folio': n=len(vals)
    else: n=min(8,max(2,len(vals)//4))
    train+=vals[:n]; hold+=vals[n:]
Path('cases.json').write_text(json.dumps({'training':train,'holdout':hold},ensure_ascii=False,indent=2))
Path('training.tsv').write_text('\n'.join(str(Path(c['file']).resolve()) for c in train)+'\n')
print('training',len(train),'holdout',len(hold),'total',len(cases))

if len(cases) != 471: raise SystemExit(f'Pinned upstream and Folio corpus must contain 471 cases, found {len(cases)}')
