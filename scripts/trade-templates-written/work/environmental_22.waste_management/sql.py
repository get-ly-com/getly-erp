import json,sys
c='environmental_22.waste_management.'+sys.argv[1]
d=json.load(open('out/'+c+'.json',encoding='utf-8'))
print("select core.load_written_templates('%s', $tpl$%s$tpl$::jsonb)"%(c,json.dumps(d,ensure_ascii=True,separators=(',',':'))))
