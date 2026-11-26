import json,sys,os
R=os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
for s in sys.argv[1:]:
    c='hospitality_18.entertainment_recreation.'+s
    rows=json.load(open(os.path.join(R,'out',c+'.json'),encoding='utf-8'))
    j=json.dumps(rows,ensure_ascii=True,separators=(',',':'))
    assert '$tpl$' not in j
    open(os.path.join(R,'work','hospitality_18.entertainment_recreation','load_'+s+'.sql'),'w',encoding='utf-8').write("select core.load_written_templates('%s', $tpl$%s$tpl$::jsonb);"%(c,j))
    print(s,len(rows))
