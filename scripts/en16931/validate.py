# Validates the sample e-invoices against the official rule sets.
#   XSD: UBL 2.1 and CII D16B from the KoSIT XRechnung validator configuration 2026-08-31 (lxml)
#   Schematron (XSLT 2, run with Saxon HE via saxonche):
#     EN 16931 1.3.17 UBL/CII (CEN), XRechnung 3.0.2 UBL (KoSIT config 2026-08-31),
#     Peppol BIS 3.0.22 PEPPOL-EN16931-UBL.sch (compiled with SchXslt 1.10.1)
import sys, os, glob, re
from lxml import etree
from saxonche import PySaxonProcessor
DL = sys.argv[1]; OUT = sys.argv[2]
XR = f'{DL}/xr-config/resources'
xsd = {
  'Invoice': etree.XMLSchema(etree.parse(f'{XR}/ubl/2.1/xsd/maindoc/UBL-Invoice-2.1.xsd')),
  'CreditNote': etree.XMLSchema(etree.parse(f'{XR}/ubl/2.1/xsd/maindoc/UBL-CreditNote-2.1.xsd')),
  'CrossIndustryInvoice': etree.XMLSchema(etree.parse(f'{XR}/cii/16b/xsd/CrossIndustryInvoice_100pD16B.xsd')),
}
proc = PySaxonProcessor(license=False)
xp = proc.new_xslt30_processor()
def compile_sch(sch, out):
    if os.path.exists(out): return out
    pipe = xp.compile_stylesheet(stylesheet_file=f'{DL}/schxslt/xslt/2.0/pipeline-for-svrl.xsl')
    pipe.transform_to_file(source_file=sch, output_file=out)
    return out
peppol_xsl = compile_sch(glob.glob(f'{DL}/peppol/*/rules/sch/PEPPOL-EN16931-UBL.sch')[0], f'{DL}/peppol-ubl-compiled.xsl')
sheets = {
  'EN16931-UBL 1.3.17': f'{DL}/en-ubl/xslt/EN16931-UBL-validation.xslt',
  'EN16931-CII 1.3.17': f'{DL}/en-cii/xslt/EN16931-CII-validation.xslt',
  'XRechnung-UBL 3.0.2': f'{XR}/xrechnung/3.0.2/xsl/XRechnung-UBL-validation.xsl',
  'Peppol BIS 3.0.22': peppol_xsl,
}
compiled = {k: xp.compile_stylesheet(stylesheet_file=v) for k, v in sheets.items()}
SVRL = '{http://purl.oclc.org/dsdl/svrl}'
def run(name, path):
    ex = compiled[name].transform_to_string(source_file=path)
    root = etree.fromstring(ex.encode('utf8'))
    errs, warns = [], []
    for fa in root.iter(SVRL + 'failed-assert'):
        flag = fa.get('flag') or 'error'
        text = ' '.join(''.join(fa.itertext()).split())
        (warns if flag == 'warning' else errs).append(f"{fa.get('id')}: {text[:220]}")
    return errs, warns
total_bad = 0
for f in sorted(glob.glob(f'{OUT}/*.xml')):
    base = os.path.basename(f)
    doc = etree.parse(f); tag = etree.QName(doc.getroot()).localname
    sets = ['EN16931-CII 1.3.17'] if tag == 'CrossIndustryInvoice' else ['EN16931-UBL 1.3.17'] + (['XRechnung-UBL 3.0.2'] if 'xrechnung' in base else ['Peppol BIS 3.0.22'])
    ok_xsd = xsd[tag].validate(doc)
    line = [f'{base}: XSD {"pass" if ok_xsd else "FAIL"}']
    if not ok_xsd:
        total_bad += 1
        for e in xsd[tag].error_log: line.append(f'   xsd: {e.message[:200]}')
    for s in sets:
        errs, warns = run(s, f)
        total_bad += bool(errs)
        line.append(f'   {s}: {"pass" if not errs else "FAIL"} ({len(errs)} errors, {len(warns)} warnings)')
        line += [f'     E {e}' for e in errs] + [f'     w {w}' for w in warns]
    print('\n'.join(line))
print('ALL VALID' if total_bad == 0 else f'{total_bad} problems')
