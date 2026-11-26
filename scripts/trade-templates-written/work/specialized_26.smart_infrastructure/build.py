import json, os
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, '..', '..'))
G = 'specialized_26.smart_infrastructure.'
T = ['smart_cities','smart_buildings','intelligent_transportation','smart_utilities','infrastructure_analytics','urban_technology']
base = json.load(open(os.path.join(HERE,'base.json'),encoding='utf-8'))
diff = json.load(open(os.path.join(HERE,'diff.json'),encoding='utf-8'))
K = lambda r:(r['module_key'],r['kind'],r['key'])
def inputs(t):
    if t=='smart_cities': return base
    d={K(r):r for r in diff[t]}; out=[]
    for r in base:
        if r['key'].startswith('send_'): continue
        out.append(d.pop(K(r),r))
    return out+[r for r in diff[t] if K(r) in d]
if __name__=='__main__':
    sql=[]
    for t in T:
        rows=inputs(t)
        json.dump(rows,open(os.path.join(ROOT,'in',G+t+'.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
        j=json.dumps(rows,ensure_ascii=False)
        sql.append(f"select '{t}' c, (select jsonb_agg(e order by e::text) from jsonb_array_elements(core.trade_written_input('{G}{t}')) e) = (select jsonb_agg(e order by e::text) from jsonb_array_elements($tpl${j}$tpl$::jsonb) e) ok")
    open(os.path.join(HERE,'cmp.sql'),'w',encoding='utf-8').write('\nunion all\n'.join(sql))
