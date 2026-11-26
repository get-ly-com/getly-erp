import json,sys,os
ROOT=os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..'))
c=sys.argv[1]; o=json.load(open(os.path.join(ROOT,'out',c+'.json'),encoding='utf-8'))
s=json.dumps(o,ensure_ascii=False,separators=(',',':')); assert '$tpl$' not in s
print("select core.load_written_templates('%s', $tpl$%s$tpl$::jsonb) as n;"%(c,s))
