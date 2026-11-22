# Validate PINT AE UBL files against the official schematron XSLTs (PINT AE 1.0.4 resources.zip).
# usage: python -I validate_pintae.py <artefact-root> <xml>...
import sys, os
from saxonche import PySaxonProcessor
from lxml import etree
SVRL = {'svrl': 'http://purl.oclc.org/dsdl/svrl'}
root = sys.argv[1]
fails = 0
with PySaxonProcessor(license=False) as p:
    x = p.new_xslt30_processor()
    cache = {}
    for f in sys.argv[2:]:
        txt = open(f, 'rb').read()
        kind = 'trn-creditnote' if b'<CreditNote' in txt[:2000] else 'trn-invoice'
        sb = b'selfbilling' in txt[:3000]
        base = os.path.join(root, 'sb' if sb else 'ae', kind, 'schematron')
        errs, warns = [], []
        for name in ['PINT-UBL-validation-preprocessed.xslt', 'PINT-jurisdiction-aligned-rules.xslt']:
            key = os.path.join(base, name)
            if key not in cache:
                cache[key] = x.compile_stylesheet(stylesheet_file=key)
            doc = p.parse_xml(xml_file_name=os.path.abspath(f))
            out = cache[key].transform_to_string(xdm_node=doc)
            t = etree.fromstring(out.encode('utf-8'))
            for fa in t.iterfind('.//svrl:failed-assert', SVRL):
                flag = fa.get('flag') or 'fatal'
                msg = ' '.join(''.join(fa.itertext()).split())
                (warns if flag == 'warning' else errs).append(f"[{fa.get('id')}] {msg[:260]}")
        fails += bool(errs)
        print(f"{'PASS' if not errs else 'FAIL'} {os.path.basename(f)}  errors={len(errs)} warnings={len(warns)}")
        for e in errs: print('   E', e)
        for w in warns: print('   W', w)
sys.exit(1 if fails else 0)
