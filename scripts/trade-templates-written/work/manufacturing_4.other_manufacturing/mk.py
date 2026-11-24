import json,os,sys
ROOT=os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..'))
G='manufacturing_4.other_manufacturing.'
parts=[]
for s in sys.argv[1:]:
    rows=json.load(open(os.path.join(ROOT,'out',G+s+'.json'),encoding='utf-8'))
    j=json.dumps(rows,ensure_ascii=True,separators=(',',':'))
    assert '$tpl$' not in j
    parts.append("core.load_written_templates('%s',$tpl$%s$tpl$::jsonb) as %s /*%d*/"%(G+s,j,s,len(rows)))
print('select '+',\n'.join(parts))
