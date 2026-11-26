"""Build spec_<short>.json from compact_<short>.py (S = list of key | ('send', key, noun, [lines]) | full row dict)."""
import json, sys, os, importlib.util
HERE=os.path.dirname(os.path.abspath(__file__))
for s in sys.argv[1:]:
    sp=importlib.util.spec_from_file_location('c',os.path.join(HERE,f'compact_{s}.py')); m=importlib.util.module_from_spec(sp); sp.loader.exec_module(m)
    out=[]
    for x in m.S:
        if isinstance(x,tuple):
            _,k,noun,lines=x
            out.append({"key":k,"body":{"body":f"Hello {{name}},\n\nHere are the details of your {noun} with us:\n\n"+"\n".join(lines)+"\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}","subject":f"Your {noun} details from {{company}}"},"kind":"email","title":f"Send: {noun}","module_key":"crm"})
        else: out.append(x)
    json.dump(out,open(os.path.join(HERE,f'spec_{s}.json'),'w',encoding='utf-8'),ensure_ascii=False)
