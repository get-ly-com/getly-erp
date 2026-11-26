import json,sys,hashlib,os
sys.path.insert(0, os.path.dirname(__file__))
from build_in import jb
for t in sys.argv[1:]:
    rows=json.load(open('out/professional_15.architecture_design.'+t+'.json',encoding='utf-8'))
    print(t, hashlib.md5(jb(rows).encode()).hexdigest())
