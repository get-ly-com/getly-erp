import json,sys,hashlib,jb
rows=json.load(open('../../out/real_6.residential_real_estate.'+sys.argv[1]+'.json',encoding='utf-8'))
rows.sort(key=lambda r:(r['module_key'].encode(),r['key'].encode()))
print(hashlib.md5('|'.join(jb.jb({'k':r['key'],'t':r['title'],'b':r['body']}) for r in rows).encode()).hexdigest())
