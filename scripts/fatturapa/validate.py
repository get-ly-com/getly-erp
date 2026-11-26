# Validates FatturaPA files against the official Agenzia delle Entrate XSD (Schema_VFPR12.xsd) and repeats the SDI
# content checks the XSD cannot express (Elenco controlli): totals per rate, natura rules, bollo, split payment,
# recipient code, self-invoice parties.
#   python -I scripts/fatturapa/validate.py <xsd-folder> <xml-folder>
import sys, glob, os, re
from decimal import Decimal as D
from lxml import etree

XSD_DIR, OUT = sys.argv[1], sys.argv[2]
main = os.path.join(XSD_DIR, sys.argv[3]) if len(sys.argv) > 3 else sorted(f for f in glob.glob(os.path.join(XSD_DIR, 'Schema_VFPR12*.xsd')))[-1]
print('XSD:', os.path.basename(main))
schema = etree.XMLSchema(etree.parse(main))
NATURE = {'N1', 'N2.1', 'N2.2', 'N3.1', 'N3.2', 'N3.3', 'N3.4', 'N3.5', 'N3.6', 'N4', 'N5', 'N6.1', 'N6.2', 'N6.3', 'N6.4', 'N6.5', 'N6.6', 'N6.7', 'N6.8', 'N6.9', 'N7'}
BOLLO_NATURE = {'N1', 'N2.1', 'N2.2', 'N3.5', 'N3.6', 'N4', 'N5'}

def t(el, path):
    r = el.find(path)
    return r.text if r is not None else None

def checks(doc):
    errs = []
    root = doc.getroot()
    body = root.find('FatturaElettronicaBody')
    hdr = root.find('FatturaElettronicaHeader')
    tipo = t(body, 'DatiGenerali/DatiGeneraliDocumento/TipoDocumento')
    rc = t(hdr, 'DatiTrasmissione/CodiceDestinatario')
    buyer_country = t(hdr, 'CessionarioCommittente/DatiAnagrafici/IdFiscaleIVA/IdPaese') or 'IT'
    seller_country = t(hdr, 'CedentePrestatore/DatiAnagrafici/IdFiscaleIVA/IdPaese')
    # 00311/00313: 7-char code for FPR12; XXXXXXX only for foreign buyers
    if not re.fullmatch(r'[A-Z0-9]{7}', rc or ''): errs.append('00311 CodiceDestinatario must be 7 characters for FPR12')
    if rc == 'XXXXXXX' and buyer_country == 'IT': errs.append('00313 XXXXXXX used for an Italian buyer')
    # 00417: Italian buyer needs IdFiscaleIVA or CodiceFiscale
    cc = hdr.find('CessionarioCommittente/DatiAnagrafici')
    if cc.find('IdFiscaleIVA') is None and cc.find('CodiceFiscale') is None: errs.append('00417 buyer has neither IdFiscaleIVA nor CodiceFiscale')
    # 00471/00473: self-invoices
    if tipo in ('TD16', 'TD17', 'TD18', 'TD19', 'TD20'):
        if t(hdr, 'CedentePrestatore/DatiAnagrafici/IdFiscaleIVA/IdCodice') == t(hdr, 'CessionarioCommittente/DatiAnagrafici/IdFiscaleIVA/IdCodice'):
            errs.append('00471 cedente and cessionario are the same')
        if tipo in ('TD17', 'TD18', 'TD19') and seller_country == 'IT': errs.append('00473 TD17/18/19 with an Italian cedente')
    # Lines
    groups = {}
    for ln in body.findall('DatiBeniServizi/DettaglioLinee'):
        rate = D(t(ln, 'AliquotaIVA')); nat = t(ln, 'Natura')
        q = D(t(ln, 'Quantita') or '1'); p = D(t(ln, 'PrezzoUnitario')); tot = D(t(ln, 'PrezzoTotale'))
        if abs(q * p - tot) > D('0.01'): errs.append(f'00423 line {t(ln, "NumeroLinea")}: PrezzoTotale {tot} differs from {q}x{p}')
        if rate == 0 and not nat: errs.append(f'00400 line {t(ln, "NumeroLinea")}: rate 0 without Natura')
        if rate > 0 and nat: errs.append(f'00401 line {t(ln, "NumeroLinea")}: Natura with a VAT rate')
        if nat and nat not in NATURE: errs.append(f'00445 line natura {nat} not allowed')
        groups.setdefault((rate, nat), D(0)); groups[(rate, nat)] += tot
    seen = set()
    tax_total = D(0); base_total = D(0); bollo_base = D(0)
    for r in body.findall('DatiBeniServizi/DatiRiepilogo'):
        rate = D(t(r, 'AliquotaIVA')); nat = t(r, 'Natura'); imp = D(t(r, 'ImponibileImporto')); tax = D(t(r, 'Imposta'))
        es = t(r, 'EsigibilitaIVA')
        seen.add((rate, nat))
        if rate == 0 and not nat: errs.append('00429 riepilogo rate 0 without Natura')
        if rate > 0 and nat: errs.append('00430 riepilogo Natura with a rate')
        # 00421: Imposta = Imponibile x Aliquota (tolerance 1 cent)
        if abs((imp * rate / 100).quantize(D('0.01')) - tax) > D('0.01'): errs.append(f'00421 Imposta {tax} != {imp} x {rate}%')
        # 00422: Imponibile = sum of lines (+ SpeseAccessorie + Arrotondamento), tolerance 1 euro
        exp = groups.get((rate, nat), D(0)) + D(t(r, 'SpeseAccessorie') or '0') + D(t(r, 'Arrotondamento') or '0')
        if abs(exp - imp) > D('1'): errs.append(f'00422 ImponibileImporto {imp} != lines {exp}')
        if es == 'S' and nat and nat.startswith('N6'): errs.append('00420 split payment with N6')
        tax_total += tax; base_total += imp
        if nat in BOLLO_NATURE: bollo_base += imp
    for k in groups:
        if k not in seen: errs.append(f'00419 no DatiRiepilogo for rate {k[0]} natura {k[1]}')
    total = t(body, 'DatiGenerali/DatiGeneraliDocumento/ImportoTotaleDocumento')
    if total is not None and abs(D(total) - (base_total + tax_total)) > D('0.01'): errs.append(f'total {total} != {base_total + tax_total}')
    bollo = body.find('DatiGenerali/DatiGeneraliDocumento/DatiBollo') is not None
    if bollo_base > D('77.47') and not bollo: errs.append(f'bollo due (EUR {bollo_base} without VAT) but DatiBollo missing')
    num = t(body, 'DatiGenerali/DatiGeneraliDocumento/Numero') or ''
    if not re.search(r'\d', num): errs.append('00425 Numero has no digit')
    return errs

bad = 0
for f in sorted(glob.glob(os.path.join(OUT, '*.xml'))):
    doc = etree.parse(f)
    ok = schema.validate(doc)
    errs = [] if not ok else checks(doc)
    print(f'{os.path.basename(f)}: XSD {"pass" if ok else "FAIL"}; SDI checks {"pass" if ok and not errs else "FAIL"}')
    if not ok:
        for e in schema.error_log: print('   xsd:', e.message[:220])
    for e in errs: print('   check:', e)
    bad += (not ok) or bool(errs)
print('ALL VALID' if bad == 0 else f'{bad} files with problems')
