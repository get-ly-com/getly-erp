import json,sys
c='professional_15.accounting_tax.'+sys.argv[1]
d=json.load(open('out/'+c+'.json',encoding='utf-8'))
s=json.dumps(d,ensure_ascii=False,separators=(',',':'))
assert '$tpl$' not in s
print("select core.load_written_templates('%s', $tpl$%s$tpl$::jsonb)"%(c,s))
