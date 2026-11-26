import json,hashlib,sys,os
R=os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
for s in sys.argv[1:]:
    c='marketing_17.advertising.'+s
    rows=json.load(open(os.path.join(R,'out',c+'.json'),encoding='utf-8'))
    j=json.dumps(rows,ensure_ascii=False,separators=(',',':'))
    assert '$tpl$' not in j
    open(os.path.join(R,'work','marketing_17.advertising','load_'+s+'.sql'),'w',encoding='utf-8').write("select core.load_written_templates('%s', $tpl$%s$tpl$::jsonb);"%(c,j))
    parts=[]
    for r in sorted(rows,key=lambda r:(r['module_key'],r['kind'],r['key'])):
        b=r['body']; parts.append('|'.join([r['module_key'],r['kind'],r['key'],r['title'],b.get('subject',''),b.get('body',''),'\n'.join(b.get('replies',[]))]))
    print(s,len(rows),hashlib.md5('\n#\n'.join(parts).encode()).hexdigest())
