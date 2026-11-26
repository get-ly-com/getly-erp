import json,sys,hashlib
c='professional_15.accounting_tax.'+sys.argv[1]
d=json.load(open('out/'+c+'.json',encoding='utf-8'))
h=[]
for r in sorted(d,key=lambda r:r['key']):
    b=r['body']; s=r['title']+'|'+b.get('subject','')+'|'+b.get('body','')+'|'+'\n'.join(b.get('replies',[]))
    h.append(r['key']+':'+hashlib.md5(s.encode()).hexdigest())
print(hashlib.md5(','.join(h).encode()).hexdigest())
