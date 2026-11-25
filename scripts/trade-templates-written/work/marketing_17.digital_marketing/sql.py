import json,sys,os,hashlib
ROOT=os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
c='marketing_17.digital_marketing.'+sys.argv[1]
d=json.load(open(os.path.join(ROOT,'out',c+'.json'),encoding='utf-8'))
j=json.dumps(d,ensure_ascii=False,separators=(',',':'))
print(f"select core.load_written_templates('{c}', $tpl${j}$tpl$::jsonb);")
rows=sorted(d,key=lambda r:(r['module_key'],r['kind'],r['key']))
def t(r):
    b=r['body']; return '~'.join([r['module_key'],r['kind'],r['key'],r['title'],b.get('subject',''),b.get('body',''),'|'.join(b.get('replies',[]))])
print('-- py md5', hashlib.md5('#'.join(t(r) for r in rows).encode('utf-8')).hexdigest(), len(rows))
