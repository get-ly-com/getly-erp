import json,sys,os
G='specialized_26.digital_assets_emerging_finance.'
s=sys.argv[1]; d=json.load(open(os.path.join('out',G+s+'.json'),encoding='utf-8'))
t=json.dumps(d,ensure_ascii=False,separators=(',',':')).replace("'","''")
print(f"select core.load_written_templates('{G}{s}', '{t}'::jsonb)")
