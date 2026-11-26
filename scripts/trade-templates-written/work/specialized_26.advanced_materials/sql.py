import json,sys
c='specialized_26.advanced_materials.'+sys.argv[1]
s=json.dumps(json.load(open('out/'+c+'.json',encoding='utf-8')),ensure_ascii=False,separators=(',',':')).replace("'","''")
print("select core.load_written_templates('%s', '%s'::jsonb);"%(c,s))
