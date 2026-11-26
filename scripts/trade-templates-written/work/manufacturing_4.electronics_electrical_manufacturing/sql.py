import json,sys,os
ROOT=os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..'))
G='manufacturing_4.electronics_electrical_manufacturing.'
for s in sys.argv[1:]:
    c=G+s; d=json.load(open(os.path.join(ROOT,'out',c+'.json'),encoding='utf-8'))
    q="select core.load_written_templates('%s', $tpl$%s$tpl$::jsonb) as n;"%(c,json.dumps(d,separators=(',',':'),ensure_ascii=True))
    open(os.path.join(os.path.dirname(os.path.abspath(__file__)),'q_'+s+'.sql'),'w').write(q)
    print(s,len(d),len(q))
