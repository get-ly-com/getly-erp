# Builds SQL that loads a snapshot of the live payroll rules into a test database, inside a transaction.
import json, sys
j=json.load(open(sys.argv[1],encoding='utf-8'))['rows'][0]
q=lambda o:"$j$"+json.dumps(o,ensure_ascii=False)+"$j$"
o=["\\set ON_ERROR_STOP on","begin;","set local client_min_messages=warning;","set local check_function_bodies=off;"]
o+= ["delete from hr.income_tax_tables where true;","insert into hr.income_tax_tables select * from jsonb_populate_recordset(null::hr.income_tax_tables,"+q(j['t'])+"::jsonb);",
"delete from hr.income_tax_next where true;","insert into hr.income_tax_next select * from jsonb_populate_recordset(null::hr.income_tax_next,"+q(j['n'])+"::jsonb);","delete from hr.builtin_overrides where true;"]
o.append("update accounting.country_packs c set pack=jsonb_set(c.pack,'{payroll}',x->'pack'->'payroll') from jsonb_array_elements("+q(j['p'])+"::jsonb) x where c.country=x->>'country';")
for f in j['f']:
    d=f['d'].replace('\r',''); o.append(d.rstrip()+";")
open(sys.argv[2],'w',encoding='utf-8',newline='\n').write("\n".join(o)+"\n")
