import sys,os
ROOT=os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
c='real_6.facilities_management.'+sys.argv[1]
t=open(os.path.join(ROOT,'out',c+'.json'),encoding='utf-8').read()
open(os.path.join(os.path.dirname(os.path.abspath(__file__)),'load_'+sys.argv[1]+'.sql'),'w',encoding='utf-8').write("select core.load_written_templates('%s', $tpl$%s$tpl$::jsonb)"%(c,t))
