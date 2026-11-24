import json,sys
c='real_6.commercial_real_estate.'+sys.argv[1]
j=json.dumps(json.load(open('out/'+c+'.json',encoding='utf-8')),ensure_ascii=False,separators=(',',':')).replace("'","''")
s="select core.load_written_templates('%s', '%s'::jsonb)"%(c,j)
open('work/real_6.commercial_real_estate/load_%s.sql'%sys.argv[1],'w',encoding='utf-8').write(s)
print(s)
