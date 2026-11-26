def E(m,k,t,s,b): return {'module_key':m,'kind':'email','key':k,'title':t,'body':{'subject':s,'body':b}}
def S(m,k,t,b): return {'module_key':m,'kind':'sms','key':k,'title':t,'body':{'body':b}}
def C(m,k,t,r): return {'module_key':m,'kind':'canned','key':k,'title':t,'body':{'replies':r}}
