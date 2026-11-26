import json, os, sys
from build import inputs, ROOT, G
from write_a import TV, RADIO, CABLE, SAT
from write_b import DIGITAL, NEWS, SPORTS, STREAM
M = {'television_broadcasting':TV,'radio_broadcasting':RADIO,'cable_television':CABLE,'satellite_television':SAT,
     'digital_broadcasting':DIGITAL,'news_broadcasting':NEWS,'sports_broadcasting':SPORTS,'streaming_platforms':STREAM}
for t, w in M.items():
    out = []
    for r in inputs(t):
        title, body = w[r['key']]
        out.append({'module_key': r['module_key'], 'kind': r['kind'], 'key': r['key'], 'title': title, 'body': body})
    json.dump(out, open(os.path.join(ROOT, 'out', G + t + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
