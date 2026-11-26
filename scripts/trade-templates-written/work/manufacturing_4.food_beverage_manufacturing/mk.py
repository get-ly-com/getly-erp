import json,sys,os
H=os.path.dirname(os.path.abspath(__file__));ROOT=os.path.abspath(os.path.join(H,'..','..'))
G='manufacturing_4.food_beverage_manufacturing.'
for s in sys.argv[1:]:
    d=json.load(open(os.path.join(ROOT,'out',G+s+'.json'),encoding='utf-8'))
    j=json.dumps(d,separators=(',',':'),ensure_ascii=True)
    assert '$tpl$' not in j
    open(os.path.join(H,'L_'+s+'.sql'),'w').write("select core.load_written_templates('%s', $tpl$%s$tpl$::jsonb) as n;"%(G+s,j))
    print(s,len(d))
