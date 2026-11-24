import json,sys,os
R=os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..')
c='information_9.artificial_intelligence.'+sys.argv[1]
o=json.load(open(os.path.join(R,'out',c+'.json'),encoding='utf-8'))
s=json.dumps(o,ensure_ascii=True,separators=(',',':')); assert '$tpl$' not in s
print(len(o)); print("select core.load_written_templates('%s', $tpl$%s$tpl$::jsonb) as n;"%(c,s))
