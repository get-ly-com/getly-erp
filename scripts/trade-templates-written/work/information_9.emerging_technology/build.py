"""Build out/<code>.json from a hand-written trade module t_<slug>.py, plus load SQL and a hash."""
import json,os,sys,importlib,hashlib
H=os.path.dirname(os.path.abspath(__file__)); R=os.path.dirname(os.path.dirname(H)); sys.path.insert(0,H)
def digest(rows):
    parts=[]
    for r in sorted(rows,key=lambda r:(r['module_key'],r['kind'],r['key'])):
        b=r['body']; parts.append('|'.join([r['module_key'],r['kind'],r['key'],r['title'],b.get('subject',''),b.get('body',''),'\n'.join(b.get('replies',[]))]))
    return hashlib.md5('#'.join(parts).encode('utf-8')).hexdigest()
for s in sys.argv[1:]:
    c='information_9.emerging_technology.'+s
    rows=importlib.import_module('t_'+s).ROWS
    src=json.load(open(os.path.join(R,'in',c+'.json'),encoding='utf-8'))
    om={}
    for r in rows:
        k=(r['module_key'],r['kind'],r['key']); assert k not in om,('dup',k); om[k]=r
    out=[]
    for r in src:
        k=(r['module_key'],r['kind'],r['key'])
        if k in om: out.append(om.pop(k))
        else: print(s,'MISSING',k)
    for k in om: print(s,'EXTRA',k)
    json.dump(out,open(os.path.join(R,'out',c+'.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
    j=json.dumps(out,ensure_ascii=True,separators=(',',':')); assert '$tpl$' not in j
    open(os.path.join(H,'load_'+s+'.sql'),'w',encoding='utf-8').write("select core.load_written_templates('%s', $tpl$%s$tpl$::jsonb);"%(c,j))
    print(s,len(out),len(src),digest(out))
