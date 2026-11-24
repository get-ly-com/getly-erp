import json,sys,os,hashlib
R=os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..')
c='information_9.software_services.'+sys.argv[1]
o=json.load(open(os.path.join(R,'out',c+'.json'),encoding='utf-8'))
s=json.dumps(o,ensure_ascii=True,separators=(',',':')); assert '$tpl$' not in s
open(os.path.join(os.path.dirname(os.path.abspath(__file__)),'load_'+sys.argv[1]+'.sql'),'w').write("select case when (select core.trade_written_todo('information_9.software_services'))::text like '%%\"%s\"%%' then core.load_written_templates('%s', $tpl$%s$tpl$::jsonb) end as n;"%(c,c,s))
def jb(b): return '{'+', '.join(json.dumps(k)+': '+json.dumps(b[k],ensure_ascii=False,separators=(', ',': ')) for k in sorted(b,key=lambda k:(len(k),k)))+'}'
rows=sorted(o,key=lambda r:(r['module_key'].encode(),r['kind'].encode(),r['key'].encode()))
h=hashlib.md5('\n'.join('%s|%s|%s|%s|%s'%(r['module_key'],r['kind'],r['key'],r['title'],jb(r['body'])) for r in rows).encode('utf-8')).hexdigest()
print(len(o),h)
