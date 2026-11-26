# Extract the JSON from a load_<slug>.sql file into out/<code>.json (single source of truth for both).
import json,os,sys,re
H=os.path.dirname(os.path.abspath(__file__)); R=os.path.dirname(os.path.dirname(H))
for slug in sys.argv[1:]:
    s=open(os.path.join(H,'load_'+slug+'.sql'),encoding='utf-8').read()
    m=re.search(r"load_written_templates\('([^']+)', \$tpl\$(.*)\$tpl\$::jsonb\)",s,re.S)
    code,js=m.group(1),m.group(2)
    rows=json.loads(js)
    json.dump(rows,open(os.path.join(R,'out',code+'.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
    print(code,len(rows))
