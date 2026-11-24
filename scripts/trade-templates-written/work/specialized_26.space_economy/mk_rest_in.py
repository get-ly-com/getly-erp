import json
def L(p): return json.load(open(p,encoding='utf-8'))
def build(base, diff, out, sends_anchor, extra_after=None, drop=None):
    src=L('in/'+base+'.json'); rep={r['key']:r for r in L(diff)}
    sends=[r for r in L(diff) if r['key'].startswith('send_')]
    res=[]
    for r in src:
        k=r['key']
        if drop and (r['module_key'],k)==drop: continue
        if k.startswith('send_'):
            if k==sends_anchor: res+=sends
            continue
        res.append(rep.get(k,r) if not (drop and k=='pack_message') else r)
        if extra_after and k==extra_after: res.append(rep['pack_message'])
    json.dump(res,open('in/'+out+'.json','w',encoding='utf-8'),ensure_ascii=False,separators=(',',':'))
p='specialized_26.space_economy.'
build(p+'earth_observation','work/specialized_26.space_economy/da_diff.json',p+'space_data_analytics','send_change_detection')
build(p+'space_exploration','work/specialized_26.space_economy/st_diff.json',p+'space_tourism','send_agency_partner_agreements',extra_after='win_back',drop=('supply_chain','pack_message'))
