import json,sys,os
ROOT=os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..'))
c='information_9.software_development.'+sys.argv[1]; o=json.load(open(os.path.join(ROOT,'out',c+'.json'),encoding='utf-8'))
s=json.dumps(o,ensure_ascii=True,separators=(',',':')); assert '$tpl$' not in s
open(os.path.join(os.path.dirname(os.path.abspath(__file__)),'load_'+sys.argv[1]+'.sql'),'w').write("select core.load_written_templates('%s', $tpl$%s$tpl$::jsonb) as n;"%(c,s))
import hashlib
print(len(o), hashlib.md5(''.join(r['key']+r['title']+json.dumps(r['body'],sort_keys=True,ensure_ascii=False) for r in sorted(o,key=lambda r:(r['module_key'],r['kind'],r['key']))).encode()).hexdigest())
