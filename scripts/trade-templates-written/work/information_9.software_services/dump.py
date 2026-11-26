import json,sys
for r in json.load(open(sys.argv[1],encoding='utf-8')):
    print(r['key'],r['kind'],r['title'],'|',json.dumps(r['body'],ensure_ascii=False))
