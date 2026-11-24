import json,sys
c=sys.argv[1]
s=json.dumps(json.load(open(f'out/{c}.json',encoding='utf-8')),ensure_ascii=False,separators=(',',':')).replace("'","''")
print(f"select core.load_written_templates('{c}', '{s}'::jsonb);")
