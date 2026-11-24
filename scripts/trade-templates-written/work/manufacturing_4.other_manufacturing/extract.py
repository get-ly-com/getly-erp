import json,os,sys
HERE=os.path.dirname(os.path.abspath(__file__))
ROOT=os.path.abspath(os.path.join(HERE,'..','..'))
G='manufacturing_4.other_manufacturing.'
def unwrap(t):
    e=t.rindex('</untrusted-data');i=t.rindex('<untrusted-data',0,e);return json.loads(t[t.index('>',i)+1:e].strip())
base=None
for line in open(sys.argv[1],encoding='utf-8'):
    try:o=json.loads(line)
    except:continue
    c=o.get('message',{}).get('content')
    if not isinstance(c,list):continue
    for x in c:
        if x.get('type')!='tool_result':continue
        cc=x.get('content')
        if isinstance(cc,list):cc=''.join(y.get('text','') for y in cc)
        if not isinstance(cc,str) or 'send_timber_chain' not in cc or '"j"' not in cc.replace('\\"','"'):continue
        try:t=json.loads(cc)['result']
        except:t=cc
        try:rows=unwrap(t)
        except Exception:continue
        if rows and 'j' in rows[0]:base=json.loads(rows[0]['j'])
assert base
json.dump(base,open(os.path.join(ROOT,'in',G+'furniture.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
d=json.load(open(sys.argv[2],encoding='utf-8'))
diffs=unwrap(json.loads(d[0]['text'])['result'])
bset=[json.dumps(r,sort_keys=True) for r in base]

keys=None
for line in open(sys.argv[1],encoding='utf-8'):
    if '|email|invoice_sent' in line and 'string_agg' not in line:
        o=json.loads(line)
        for x in o.get('message',{}).get('content',[]) if isinstance(o.get('message',{}).get('content'),list) else []:
            if x.get('type')=='tool_result':
                cc=x.get('content'); cc=''.join(y.get('text','') for y in cc) if isinstance(cc,list) else cc
                try: keys={r['x']:r['k'].split(',') for r in unwrap(json.loads(cc)['result'])}
                except Exception as e: pass
bm={(r['module_key'],r['kind'],r['key']):r for r in base}
for dd in diffs:
    short=dd['c'][len(G):]
    pos={o:r for o,r in dd['diff']}
    out=[]
    for i,k in enumerate(keys[short],1):
        out.append(pos[i] if i in pos else bm[tuple(k.split('|'))])
        assert '|'.join((out[-1]['module_key'],out[-1]['kind'],out[-1]['key']))==k
    assert len(out)==dd['n']
    json.dump(out,open(os.path.join(ROOT,'in',dd['c']+'.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
    print(short,len(out))
