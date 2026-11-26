import json,os,re
ROOT=os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..'))
G='mining_2.mining.'
TR='C:/Users/usman/.claude/projects/C--Users-usman-Documents-ALLAH-KAREEM/7fccdc00-2d8f-4d32-af0c-eb17dfa522e5/subagents/agent-af6dd4989283c0f8e.jsonl'
DF='C:/Users/usman/.claude/projects/C--Users-usman-Documents-ALLAH-KAREEM/7fccdc00-2d8f-4d32-af0c-eb17dfa522e5/tool-results/toolu_01PYEoUPvYh8C4KC4KdN64zK.json'
def inner(t):
    e=t.rindex('</untrusted-data'); i=t.rindex('<untrusted-data',0,e); return json.loads(t[t.index('>',i)+1:e].strip())
base=None
for line in open(TR,encoding='utf-8'):
    o=json.loads(line); c=o.get('message',{}).get('content')
    if not isinstance(c,list): continue
    for x in c:
        if x.get('type')=='tool_result':
            cc=x.get('content'); cc=''.join(y.get('text','') for y in cc) if isinstance(cc,list) else cc
            try: t=json.loads(cc)['result']
            except Exception: t=cc
            if 'trade_written_input' in t and '<untrusted' in t:
                try: base=inner(t)[0]['trade_written_input']
                except Exception: pass
d=json.load(open(DF,encoding='utf-8')); rows=inner(json.loads(d[0]['text'])['result'])
diff={};miss={}
for r in rows:
    if r['c'].startswith('missing:'): miss[r['c'][8:]]=set(r['jsonb_agg'])
    else: diff[r['c']]=r['jsonb_agg']
K=lambda r:(r['module_key'],r['kind'],r['key'])
json.dump(base,open(os.path.join(ROOT,'in',G+'coal_mining.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
sql=[]
for c,dd in diff.items():
    dm={K(r):r for r in dd}; out=[]
    for r in base:
        if r['key'] in miss.get(c,()): continue
        out.append(dm.pop(K(r),r))
    out+=[r for r in dd if K(r) in dm]
    json.dump(out,open(os.path.join(ROOT,'in',G+c+'.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
for c in ['coal_mining']+list(diff):
    j=open(os.path.join(ROOT,'in',G+c+'.json'),encoding='utf-8').read()
    sql.append(f"select '{c}' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('{G}{c}')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl${j}$tpl$::jsonb) e) ok")
open('cmp.sql','w',encoding='utf-8').write('\nunion all\n'.join(sql))
print(len(diff), {c:len(dd) for c,dd in diff.items()})
