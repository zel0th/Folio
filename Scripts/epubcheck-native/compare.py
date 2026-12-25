import json, subprocess, collections, concurrent.futures, os, pathlib, hashlib, time, re, sys
D=pathlib.Path.cwd().resolve()
cases=json.loads((D/'cases.json').read_text())
entries=[(part,c) for part in ['training','holdout'] for c in cases[part]]
binary=pathlib.Path(sys.argv[1]).resolve(); result_dir=pathlib.Path(sys.argv[2]).resolve(); result_dir.mkdir(exist_ok=True); out=result_dir/'reports';out.mkdir(exist_ok=True)
# OCFContainer.java generates a fresh synthetic archive root UUID per invocation.
UUID_HOST = re.compile(r'https://[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.epubcheck\.w3c\.org', re.I)
def normalized(data):
    ck=data['checker']
    counts=tuple(ck[x] for x in ('nFatal','nError','nWarning','nUsage'))
    # Only nondeterministic checkDate and elapsedTime omitted. Compare exact diagnostic
    # text, severity, ID, count, source-file locations, suggestions and context.
    messages=sorted(UUID_HOST.sub('https://<generated>.epubcheck.w3c.org',json.dumps(x,ensure_ascii=False,sort_keys=True)) for x in data['messages'])
    return (ck['checkerVersion'],counts,messages)
def check(entry):
    part,c=entry
    path=(D/c['file']).resolve(); report=out/(path.name+'.json')
    expected=D/'jvm-reports'/(path.name+'.json')
    expected_json=json.loads(expected.read_text())
    status=1 if expected_json['checker']['nFatal']+expected_json['checker']['nError'] else 0
    before=hashlib.sha256(path.read_bytes()).hexdigest()
    try:
        report.unlink(missing_ok=True)
        start=time.monotonic()
        command=[str(binary),'-Xmx512m','-Djava.awt.headless=true','-Djava.io.tmpdir='+str(D/'native-home'),'-Duser.home='+str(D/'native-home'),str(path),'--json',str(report),'--quiet','--locale','en','--maxOfEachMessage','25']
        if sys.platform=='darwin':
            command=['/usr/bin/sandbox-exec','-D','scratch='+str(D),'-p','(version 1) (allow default) (deny network*) (deny file-write*) (allow file-write* (subpath (param "scratch")))']+command
        p=subprocess.run(command,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=60,env={'PATH':'/usr/bin:/bin','HOME':str(D/'native-home'),'LANG':'en_US.UTF-8'})
        result={'part':part,'case':c['source'],'file':path.name,'expected_status':status,'actual_status':p.returncode,'seconds':time.monotonic()-start}
        if report.is_file():
            a=normalized(expected_json); b=normalized(json.loads(report.read_text()))
            result['exact_messages_counts']=a==b
            if a!=b:
                result['expected_counts']=a[1];result['actual_counts']=b[1]
                result['expected_only']=list((collections.Counter(a[2])-collections.Counter(b[2])).elements())[:8]
                result['actual_only']=list((collections.Counter(b[2])-collections.Counter(a[2])).elements())[:8]
        else: result['exact_messages_counts']=False
        result['unchanged']=before==hashlib.sha256(path.read_bytes()).hexdigest()
        result['match']=result['exact_messages_counts'] and status==p.returncode and result['unchanged']
        if not result['match']: result['stderr']=(p.stdout+p.stderr).decode(errors='replace')[-2000:]
        return result
    except Exception as e: return {'part':part,'case':c['source'],'file':path.name,'match':False,'error':str(e)}
(D/'native-home').mkdir(exist_ok=True)
with concurrent.futures.ThreadPoolExecutor(max_workers=3) as ex, (result_dir/'comparison.jsonl').open('w') as f:
    for i,r in enumerate(ex.map(check,entries),1):
        f.write(json.dumps(r,ensure_ascii=False)+'\n');f.flush()
        if not r['match'] or i%25==0: print(i,r['file'],r['match'],r.get('expected_counts'),r.get('actual_counts'),r.get('stderr','')[-300:],flush=True)

rows=[json.loads(line) for line in (result_dir/'comparison.jsonl').read_text().splitlines()]
bad=[row for row in rows if not row['match']]
print(f"EPUBCheck parity: {len(rows)-len(bad)}/{len(rows)} exact reports (only random internal archive root UUID normalized)",flush=True)
if len(rows)!=len(entries) or bad:
    raise SystemExit(1)
