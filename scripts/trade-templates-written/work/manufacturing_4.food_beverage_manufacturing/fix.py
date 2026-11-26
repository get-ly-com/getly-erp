import json,os,hashlib
H=os.path.dirname(os.path.abspath(__file__));ROOT=os.path.abspath(os.path.join(H,'..','..'));G='manufacturing_4.food_beverage_manufacturing.'
def jt(v):
    if isinstance(v,dict):
        ks=sorted(v,key=lambda k:(len(k.encode()),k.encode()))
        return '{'+', '.join(json.dumps(k,ensure_ascii=False)+': '+jt(v[k]) for k in ks)+'}'
    if isinstance(v,list): return '['+', '.join(jt(x) for x in v)+']'
    return json.dumps(v,ensure_ascii=False)
L=lambda c:json.load(open(os.path.join(ROOT,'in',G+c+'.json'),encoding='utf-8'))
base=L('poultry_processing'); bk={r['key']:r for r in base}
PK=[r['key'] for r in base]
B=None;W=None
for line in open(os.path.join(H,'keys.txt')):
    c,h,k=line.split()
    rows=L(c); spec=[r for r in rows if r['key'] not in bk or r!=bk[r['key']]]
    sk={r['key']:r for r in rows}
    if k=='-': order=PK
    elif k=='S': order=[x if x!='send_poultry_supply_and_grower_contracts' else 'X' for x in PK]
    elif k=='B': order=B
    elif k=='D': order=W
    else: order=k.split(',')
    if c=='bakery_products': B=order
    if c=='bottled_water': W=[x for x in order]
    res=[]
    for x in order:
        if x=='X': x=[s for s in sk if s.startswith('send_') and s!='send_supplier_approvals'][0]
        if c in('soft_drinks','juice_manufacturing') and x=='send_water_supply_contracts': x=[s for s in sk if s.startswith('send_') and s!='send_supplier_approvals'][0]
        res.append(sk[x] if x in sk else bk[x])
    if c in('soft_drinks','juice_manufacturing'):
        # their send_ comes before supplier_approvals
        i=[j for j,r in enumerate(res) if r['key']=='send_supplier_approvals'][0]; res[i],res[i+1]=res[i+1],res[i]
    json.dump(res,open(os.path.join(ROOT,'in',G+c+'.json'),'w',encoding='utf-8'),ensure_ascii=False,indent=1)
    print(c,len(res),hashlib.md5(jt(res).encode()).hexdigest()==h)
