import json,sys,os
ROOT=os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..'))
G='marketing_17.public_relations.'
T=sys.argv[1]
def payloads():
    for line in open(T,encoding='utf-8'):
        try: o=json.loads(line)
        except: continue
        c=o.get('message',{}).get('content')
        if not isinstance(c,list): continue
        for x in c:
            if x.get('type')=='tool_result':
                cc=x.get('content'); 
                if isinstance(cc,list): cc=''.join(y.get('text','') for y in cc)
                yield cc
base=diff=None
for t in payloads():
    try: t=json.loads(t)['result']
    except: pass
    if '</untrusted-data' not in t: continue
    try: e=t.rindex('</untrusted-data'); i=t.rindex('<untrusted-data',0,e); s=t[t.index('>',i)+1:e].strip()
    except ValueError: continue
    try: rows=json.loads(s)
    except: continue
    if rows and 'trade_written_input' in rows[0]: base=rows[0]['trade_written_input']; base=json.loads(base) if isinstance(base,str) else base
    if rows and 'c' in rows[0] and 'jsonb_agg' in rows[0]: diff={r['c']:r['jsonb_agg'] for r in rows if not r['c'].startswith('missing:')}
K=lambda r:(r['module_key'],r['kind'],r['key'])
json.dump(base,open(os.path.join(ROOT,'in',G+'corporate_pr.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
sql=[]
for c,d in diff.items():
    dm={K(r):r for r in d}; out=[]
    for r in base:
        if r['key'].startswith('send_'): continue
        out.append(dm.pop(K(r),r))
    out+= [r for r in d if K(r) in dm]
    json.dump(out,open(os.path.join(ROOT,'in',G+c+'.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
for c in ['corporate_pr']+list(diff):
    j=open(os.path.join(ROOT,'in',G+c+'.json'),encoding='utf-8').read()
    sql.append(f"select '{c}' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('{G}{c}')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl${j}$tpl$::jsonb) e) ok")
open('cmp.sql','w',encoding='utf-8').write('\nunion all\n'.join(sql))
print(len(base),{c:len(v) for c,v in diff.items()})
