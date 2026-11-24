import json,hashlib
P='telecommunications_10.content_production.'
film=json.load(open('in/'+P+'film_production.json',encoding='utf-8'))
d=json.load(open('work/telecommunications_10.content_production/diff.json',encoding='utf-8'))
for g in d['rows']:
    s=g['s']; new={x['i']:x['r'] for x in g['jsonb_agg']}
    out=[film[int(m)] if m!='n' else new[i] for i,m in enumerate(d['map'][s].split(','))]
    txt=json.dumps(out,ensure_ascii=False)
    open('in/'+P+s+'.json','w',encoding='utf-8').write(txt)
    print(s,len(out),hashlib.md5(txt.encode()).hexdigest())
