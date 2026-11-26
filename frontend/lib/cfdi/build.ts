import { node, xmlDoc } from './xml';
import type { Attrs, Node } from './xml';

// CFDI 4.0 (Anexo 20, versión 4.0) with the Pagos 2.0 complement: the XML, the cadena original and
// the seal. The cadena original follows SAT's cadenaoriginal_4_0.xslt (with utilerias.xslt and
// Pagos20.xslt): "||" + every attribute value in the XSLT's order, whitespace-normalised, joined by
// "|", ending "||"; optional attributes are left out when empty. tests/cfdi.test.mts compares this
// with the official XSLT and validates the XML against the official XSD. Server only.

export const NS_CFDI = 'http://www.sat.gob.mx/cfd/4';
export const NS_PAGO = 'http://www.sat.gob.mx/Pagos20';
export const NS_XSI = 'http://www.w3.org/2001/XMLSchema-instance';
const LOC_CFDI = 'http://www.sat.gob.mx/cfd/4 http://www.sat.gob.mx/sitio_internet/cfd/4/cfdv40.xsd';
const LOC_PAGO = 'http://www.sat.gob.mx/Pagos20 http://www.sat.gob.mx/sitio_internet/cfd/Pagos/Pagos20.xsd';

export type Tax = { base: number; impuesto: '001' | '002' | '003'; tipoFactor: 'Tasa' | 'Cuota' | 'Exento'; tasaOCuota?: number | null; importe?: number | null };
export type Concepto = {
  claveProdServ: string; noIdentificacion?: string | null; cantidad: number; claveUnidad: string; unidad?: string | null;
  descripcion: string; valorUnitario: number; importe: number; descuento?: number | null; objetoImp: string;
  traslados: Tax[]; retenciones: Tax[];
};
export type DoctoRelacionado = {
  idDocumento: string; serie?: string | null; folio?: string | null; monedaDR: string; equivalenciaDR?: number | null;
  numParcialidad: number; impSaldoAnt: number; impPagado: number; impSaldoInsoluto: number; objetoImpDR: string;
  trasladosDR: Tax[]; retencionesDR: Tax[];
};
export type Pago = {
  fechaPago: string; formaDePagoP: string; monedaP: string; tipoCambioP?: number | null; monto: number; numOperacion?: string | null;
  doctos: DoctoRelacionado[];
};
export type Comprobante = {
  serie?: string | null; folio?: string | null; fecha: string; formaPago?: string | null; noCertificado: string; certificado: string;
  condicionesDePago?: string | null; subTotal: number; descuento?: number | null; moneda: string; tipoCambio?: number | null; total: number;
  tipo: 'I' | 'E' | 'P'; exportacion: string; metodoPago?: 'PUE' | 'PPD' | null; lugarExpedicion: string;
  informacionGlobal?: { periodicidad: string; meses: string; anio: number } | null;
  relacionados?: { tipoRelacion: string; uuids: string[] }[];
  emisor: { rfc: string; nombre: string; regimenFiscal: string };
  receptor: { rfc: string; nombre: string; domicilioFiscal: string; residenciaFiscal?: string | null; numRegIdTrib?: string | null; regimenFiscal: string; usoCFDI: string };
  conceptos: Concepto[];
  pagos?: Pago[] | null;
};

// ------------------------------------------------------------------ number formats
const round = (v: number, d: number) => { const f = 10 ** d; return Math.round((v + Number.EPSILON * Math.sign(v)) * f) / f; };
export const money = (v: number, d = 2) => round(v, d).toFixed(d);
export const rate = (v: number) => v.toFixed(6);
const qty = (v: number) => { const s = round(v, 6).toFixed(6).replace(/0+$/, '').replace(/\.$/, ''); return s || '0'; };
const unit = (v: number) => { const s = round(v, 6).toFixed(6).replace(/(\.\d\d\d*?)0+$/, '$1'); return s; };

// ------------------------------------------------------------------ the XML
const taxAttrs = (t: Tax, sfx = ''): Attrs => [
  ['Base' + sfx, money(t.base)], ['Impuesto' + sfx, t.impuesto], ['TipoFactor' + sfx, t.tipoFactor],
  ['TasaOCuota' + sfx, t.tipoFactor === 'Exento' ? null : rate(t.tasaOCuota ?? 0)],
  ['Importe' + sfx, t.tipoFactor === 'Exento' ? null : money(t.importe ?? 0)]
];

type TaxGroup = { impuesto: Tax['impuesto']; tipoFactor: Tax['tipoFactor']; tasaOCuota: number | null; base: number; importe: number };

// Comprobante-level totals: traslados grouped by tax, factor and rate; retenciones by tax
export function totals(conceptos: Concepto[]) {
  const tras = new Map<string, TaxGroup>();
  const ret = new Map<string, { impuesto: Tax['impuesto']; importe: number }>();
  for (const c of conceptos) {
    if (c.objetoImp !== '02' && c.objetoImp !== '06' && c.objetoImp !== '07' && c.objetoImp !== '08') continue;
    for (const t of c.traslados) {
      const k = `${t.impuesto}|${t.tipoFactor}|${t.tipoFactor === 'Exento' ? '' : rate(t.tasaOCuota ?? 0)}`;
      const g = tras.get(k) || { impuesto: t.impuesto, tipoFactor: t.tipoFactor, tasaOCuota: t.tipoFactor === 'Exento' ? null : (t.tasaOCuota ?? 0), base: 0, importe: 0 };
      g.base += round(t.base, 2); g.importe += round(t.importe ?? 0, 2);
      tras.set(k, g);
    }
    for (const t of c.retenciones) {
      const g = ret.get(t.impuesto) || { impuesto: t.impuesto, importe: 0 };
      g.importe += round(t.importe ?? 0, 2);
      ret.set(t.impuesto, g);
    }
  }
  const traslados = [...tras.values()];
  const retenciones = [...ret.values()];
  const totalTrasladados = traslados.some((t) => t.tipoFactor !== 'Exento') ? round(traslados.reduce((s, t) => s + t.importe, 0), 2) : null;
  const totalRetenidos = retenciones.length ? round(retenciones.reduce((s, t) => s + t.importe, 0), 2) : null;
  return { traslados, retenciones, totalTrasladados, totalRetenidos };
}

function conceptoNode(c: Concepto): Node {
  const taxed = c.traslados.length || c.retenciones.length;
  return node('cfdi:Concepto', [
    ['ClaveProdServ', c.claveProdServ], ['NoIdentificacion', c.noIdentificacion], ['Cantidad', qty(c.cantidad)], ['ClaveUnidad', c.claveUnidad],
    ['Unidad', c.unidad], ['Descripcion', c.descripcion], ['ValorUnitario', unit(c.valorUnitario)], ['Importe', money(c.importe)],
    ['Descuento', c.descuento ? money(c.descuento) : null], ['ObjetoImp', c.objetoImp]
  ], taxed ? node('cfdi:Impuestos', [],
    c.traslados.length ? node('cfdi:Traslados', [], ...c.traslados.map((t) => node('cfdi:Traslado', taxAttrs(t)))) : null,
    c.retenciones.length ? node('cfdi:Retenciones', [], ...c.retenciones.map((t) => node('cfdi:Retencion', taxAttrs(t)))) : null) : null);
}

function pagosNode(pagos: Pago[]): Node {
  const t = pagosTotals(pagos);
  return node('pago20:Pagos', [['Version', '2.0']],
    node('pago20:Totales', [
      ['TotalRetencionesIVA', t.retIVA], ['TotalRetencionesISR', t.retISR], ['TotalRetencionesIEPS', t.retIEPS],
      ['TotalTrasladosBaseIVA16', t.base16], ['TotalTrasladosImpuestoIVA16', t.iva16], ['TotalTrasladosBaseIVA8', t.base8],
      ['TotalTrasladosImpuestoIVA8', t.iva8], ['TotalTrasladosBaseIVA0', t.base0], ['TotalTrasladosImpuestoIVA0', t.iva0],
      ['TotalTrasladosBaseIVAExento', t.baseEx], ['MontoTotalPagos', t.monto]
    ]),
    ...pagos.map(pagoNode));
}

function doctoNode(p: Pago, d: DoctoRelacionado): Node {
  const impDR = d.objetoImpDR === '02' && (d.trasladosDR.length || d.retencionesDR.length) ? node('pago20:ImpuestosDR', [],
    d.retencionesDR.length ? node('pago20:RetencionesDR', [], ...d.retencionesDR.map((x) => node('pago20:RetencionDR', taxAttrs(x, 'DR')))) : null,
    d.trasladosDR.length ? node('pago20:TrasladosDR', [], ...d.trasladosDR.map((x) => node('pago20:TrasladoDR', taxAttrs(x, 'DR')))) : null) : null;
  return node('pago20:DoctoRelacionado', [
    ['IdDocumento', d.idDocumento], ['Serie', d.serie], ['Folio', d.folio], ['MonedaDR', d.monedaDR],
    ['EquivalenciaDR', d.monedaDR === p.monedaP ? '1' : d.equivalenciaDR != null ? String(round(d.equivalenciaDR, 10)) : null],
    ['NumParcialidad', String(d.numParcialidad)], ['ImpSaldoAnt', money(d.impSaldoAnt)], ['ImpPagado', money(d.impPagado)],
    ['ImpSaldoInsoluto', money(d.impSaldoInsoluto)], ['ObjetoImpDR', d.objetoImpDR]
  ], impDR);
}

function pagoNode(p: Pago): Node {
  const imp = impuestosP(p);
  const ret = imp.retenciones.length ? node('pago20:RetencionesP', [],
    ...imp.retenciones.map((r) => node('pago20:RetencionP', [['ImpuestoP', r.impuesto], ['ImporteP', money(r.importe)]]))) : null;
  const tras = imp.traslados.length ? node('pago20:TrasladosP', [], ...imp.traslados.map((x) => node('pago20:TrasladoP', [
    ['BaseP', money(x.base)], ['ImpuestoP', x.impuesto], ['TipoFactorP', x.tipoFactor],
    ['TasaOCuotaP', x.tipoFactor === 'Exento' ? null : rate(x.tasaOCuota ?? 0)], ['ImporteP', x.tipoFactor === 'Exento' ? null : money(x.importe)]
  ]))) : null;
  return node('pago20:Pago', [
    ['FechaPago', p.fechaPago], ['FormaDePagoP', p.formaDePagoP], ['MonedaP', p.monedaP],
    ['TipoCambioP', p.monedaP === 'MXN' ? '1' : p.tipoCambioP != null ? String(round(p.tipoCambioP, 6)) : null],
    ['Monto', money(p.monto)], ['NumOperacion', p.numOperacion]
  ], ...p.doctos.map((d) => doctoNode(p, d)), ret || tras ? node('pago20:ImpuestosP', [], ret, tras) : null);
}

// ImpuestosP: the DR taxes of a payment, grouped, converted to the payment currency (divide by EquivalenciaDR)
export function impuestosP(p: Pago) {
  const tras = new Map<string, TaxGroup>();
  const ret = new Map<string, { impuesto: Tax['impuesto']; importe: number }>();
  for (const d of p.doctos) {
    if (d.objetoImpDR !== '02') continue;
    const eq = d.monedaDR === p.monedaP ? 1 : (d.equivalenciaDR || 1);
    for (const t of d.trasladosDR) {
      const k = `${t.impuesto}|${t.tipoFactor}|${t.tipoFactor === 'Exento' ? '' : rate(t.tasaOCuota ?? 0)}`;
      const g = tras.get(k) || { impuesto: t.impuesto, tipoFactor: t.tipoFactor, tasaOCuota: t.tipoFactor === 'Exento' ? null : (t.tasaOCuota ?? 0), base: 0, importe: 0 };
      g.base += t.base / eq; g.importe += (t.importe ?? 0) / eq;
      tras.set(k, g);
    }
    for (const t of d.retencionesDR) {
      const g = ret.get(t.impuesto) || { impuesto: t.impuesto, importe: 0 };
      g.importe += (t.importe ?? 0) / eq;
      ret.set(t.impuesto, g);
    }
  }
  return { traslados: [...tras.values()], retenciones: [...ret.values()] };
}

// Totales: in MXN (payment amounts times TipoCambioP)
export function pagosTotals(pagos: Pago[]) {
  let retIVA = 0, retISR = 0, retIEPS = 0, base16 = 0, iva16 = 0, base8 = 0, iva8 = 0, base0 = 0, iva0 = 0, baseEx = 0, monto = 0;
  let has16 = false, has8 = false, has0 = false, hasEx = false, hasRIVA = false, hasRISR = false, hasRIEPS = false;
  for (const p of pagos) {
    const fx = p.monedaP === 'MXN' ? 1 : (p.tipoCambioP || 1);
    monto += p.monto * fx;
    const imp = impuestosP(p);
    for (const r of imp.retenciones) {
      if (r.impuesto === '002') { retIVA += r.importe * fx; hasRIVA = true; }
      if (r.impuesto === '001') { retISR += r.importe * fx; hasRISR = true; }
      if (r.impuesto === '003') { retIEPS += r.importe * fx; hasRIEPS = true; }
    }
    for (const t of imp.traslados) {
      if (t.impuesto !== '002') continue;
      if (t.tipoFactor === 'Exento') { baseEx += t.base * fx; hasEx = true; }
      else if (Math.abs((t.tasaOCuota ?? 0) - 0.16) < 1e-9) { base16 += t.base * fx; iva16 += t.importe * fx; has16 = true; }
      else if (Math.abs((t.tasaOCuota ?? 0) - 0.08) < 1e-9) { base8 += t.base * fx; iva8 += t.importe * fx; has8 = true; }
      else if ((t.tasaOCuota ?? 0) === 0) { base0 += t.base * fx; iva0 += t.importe * fx; has0 = true; }
    }
  }
  const m = (on: boolean, v: number) => (on ? money(v) : null);
  return {
    retIVA: m(hasRIVA, retIVA), retISR: m(hasRISR, retISR), retIEPS: m(hasRIEPS, retIEPS),
    base16: m(has16, base16), iva16: m(has16, iva16), base8: m(has8, base8), iva8: m(has8, iva8),
    base0: m(has0, base0), iva0: m(has0, iva0), baseEx: m(hasEx, baseEx), monto: money(monto)
  };
}

function comprobanteAttrs(c: Comprobante, sello: string | null): Attrs {
  return [
    ['xmlns:cfdi', NS_CFDI], ...(c.pagos ? [['xmlns:pago20', NS_PAGO]] as Attrs : []), ['xmlns:xsi', NS_XSI],
    ['xsi:schemaLocation', c.pagos ? `${LOC_CFDI} ${LOC_PAGO}` : LOC_CFDI],
    ['Version', '4.0'], ['Serie', c.serie], ['Folio', c.folio], ['Fecha', c.fecha], ['Sello', sello ?? ''], ['FormaPago', c.formaPago],
    ['NoCertificado', c.noCertificado], ['Certificado', c.certificado], ['CondicionesDePago', c.condicionesDePago],
    ['SubTotal', c.tipo === 'P' ? '0' : money(c.subTotal)], ['Descuento', c.descuento ? money(c.descuento) : null],
    ['Moneda', c.moneda], ['TipoCambio', c.tipoCambio != null && c.moneda !== 'MXN' && c.moneda !== 'XXX' ? String(round(c.tipoCambio, 6)) : null],
    ['Total', c.tipo === 'P' ? '0' : money(c.total)], ['TipoDeComprobante', c.tipo], ['Exportacion', c.exportacion],
    ['MetodoPago', c.metodoPago], ['LugarExpedicion', c.lugarExpedicion]
  ];
}

export function toXml(c: Comprobante, sello: string | null): string {
  const t = c.tipo === 'P' ? null : totals(c.conceptos);
  let impuestos: Node | null = null;
  if (t && (t.traslados.length || t.retenciones.length)) {
    const ret = t.retenciones.length ? node('cfdi:Retenciones', [],
      ...t.retenciones.map((r) => node('cfdi:Retencion', [['Impuesto', r.impuesto], ['Importe', money(r.importe)]]))) : null;
    const tras = t.traslados.length ? node('cfdi:Traslados', [], ...t.traslados.map((x) => node('cfdi:Traslado', [
      ['Base', money(x.base)], ['Impuesto', x.impuesto], ['TipoFactor', x.tipoFactor],
      ['TasaOCuota', x.tipoFactor === 'Exento' ? null : rate(x.tasaOCuota ?? 0)], ['Importe', x.tipoFactor === 'Exento' ? null : money(x.importe)]
    ]))) : null;
    impuestos = node('cfdi:Impuestos', [
      ['TotalImpuestosRetenidos', t.totalRetenidos != null ? money(t.totalRetenidos) : null],
      ['TotalImpuestosTrasladados', t.totalTrasladados != null ? money(t.totalTrasladados) : null]
    ], ret, tras);
  }
  const root = node('cfdi:Comprobante', comprobanteAttrs(c, sello),
    c.informacionGlobal ? node('cfdi:InformacionGlobal', [['Periodicidad', c.informacionGlobal.periodicidad], ['Meses', c.informacionGlobal.meses], ['Año', String(c.informacionGlobal.anio)]]) : null,
    ...(c.relacionados || []).map((r) => node('cfdi:CfdiRelacionados', [['TipoRelacion', r.tipoRelacion]], ...r.uuids.map((u) => node('cfdi:CfdiRelacionado', [['UUID', u.toUpperCase()]])))),
    node('cfdi:Emisor', [['Rfc', c.emisor.rfc], ['Nombre', c.emisor.nombre], ['RegimenFiscal', c.emisor.regimenFiscal]]),
    node('cfdi:Receptor', [['Rfc', c.receptor.rfc], ['Nombre', c.receptor.nombre], ['DomicilioFiscalReceptor', c.receptor.domicilioFiscal],
      ['ResidenciaFiscal', c.receptor.residenciaFiscal], ['NumRegIdTrib', c.receptor.numRegIdTrib], ['RegimenFiscalReceptor', c.receptor.regimenFiscal], ['UsoCFDI', c.receptor.usoCFDI]]),
    node('cfdi:Conceptos', [], ...c.conceptos.map(conceptoNode)),
    impuestos,
    c.pagos ? node('cfdi:Complemento', [], pagosNode(c.pagos)) : null);
  return xmlDoc(root);
}

// ------------------------------------------------------------------ the cadena original
// Walks the same XML tree in the order of cadenaoriginal_4_0.xslt. Comprobante: its own attributes,
// then InformacionGlobal, CfdiRelacionados, Emisor, Receptor, Conceptos, Impuestos (Retenciones,
// TotalImpuestosRetenidos, Traslados, TotalImpuestosTrasladados), then the complements.
const norm = (v: string) => v.replace(/[ \t\r\n]+/g, ' ').trim();
const ORDER: Record<string, string[]> = {
  'cfdi:Comprobante': ['Version', 'Serie', 'Folio', 'Fecha', 'FormaPago', 'NoCertificado', 'CondicionesDePago', 'SubTotal', 'Descuento', 'Moneda', 'TipoCambio', 'Total', 'TipoDeComprobante', 'Exportacion', 'MetodoPago', 'LugarExpedicion', 'Confirmacion'],
  'cfdi:InformacionGlobal': ['Periodicidad', 'Meses', 'Año'],
  'cfdi:CfdiRelacionados': ['TipoRelacion'],
  'cfdi:CfdiRelacionado': ['UUID'],
  'cfdi:Emisor': ['Rfc', 'Nombre', 'RegimenFiscal', 'FacAtrAdquirente'],
  'cfdi:Receptor': ['Rfc', 'Nombre', 'DomicilioFiscalReceptor', 'ResidenciaFiscal', 'NumRegIdTrib', 'RegimenFiscalReceptor', 'UsoCFDI'],
  'cfdi:Concepto': ['ClaveProdServ', 'NoIdentificacion', 'Cantidad', 'ClaveUnidad', 'Unidad', 'Descripcion', 'ValorUnitario', 'Importe', 'Descuento', 'ObjetoImp'],
  'cfdi:Traslado': ['Base', 'Impuesto', 'TipoFactor', 'TasaOCuota', 'Importe'],
  'cfdi:Retencion': ['Base', 'Impuesto', 'TipoFactor', 'TasaOCuota', 'Importe'],
  'pago20:Pagos': ['Version'],
  'pago20:Totales': ['TotalRetencionesIVA', 'TotalRetencionesISR', 'TotalRetencionesIEPS', 'TotalTrasladosBaseIVA16', 'TotalTrasladosImpuestoIVA16', 'TotalTrasladosBaseIVA8', 'TotalTrasladosImpuestoIVA8', 'TotalTrasladosBaseIVA0', 'TotalTrasladosImpuestoIVA0', 'TotalTrasladosBaseIVAExento', 'MontoTotalPagos'],
  'pago20:Pago': ['FechaPago', 'FormaDePagoP', 'MonedaP', 'TipoCambioP', 'Monto', 'NumOperacion', 'RfcEmisorCtaOrd', 'NomBancoOrdExt', 'CtaOrdenante', 'RfcEmisorCtaBen', 'CtaBeneficiario', 'TipoCadPago', 'CertPago', 'CadPago', 'SelloPago'],
  'pago20:DoctoRelacionado': ['IdDocumento', 'Serie', 'Folio', 'MonedaDR', 'EquivalenciaDR', 'NumParcialidad', 'ImpSaldoAnt', 'ImpPagado', 'ImpSaldoInsoluto', 'ObjetoImpDR'],
  'pago20:RetencionDR': ['BaseDR', 'ImpuestoDR', 'TipoFactorDR', 'TasaOCuotaDR', 'ImporteDR'],
  'pago20:TrasladoDR': ['BaseDR', 'ImpuestoDR', 'TipoFactorDR', 'TasaOCuotaDR', 'ImporteDR'],
  'pago20:RetencionP': ['ImpuestoP', 'ImporteP'],
  'pago20:TrasladoP': ['BaseP', 'ImpuestoP', 'TipoFactorP', 'TasaOCuotaP', 'ImporteP']
};

function parse(xml: string): Node {
  // Reads back the XML this module wrote (no comments, CDATA or mixed text), so the cadena comes from
  // exactly what is sent. Attribute values are unescaped.
  const un = (s: string) => s.replace(/&#x([0-9a-f]+);/gi, (_, h) => String.fromCharCode(parseInt(h, 16))).replace(/&quot;/g, '"').replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&amp;/g, '&');
  const re = /<(\/?)([A-Za-z0-9_:.-]+)((?:\s+[^\s=]+="[^"]*")*)\s*(\/?)>/g;
  const stack: Node[] = [];
  let root: Node | null = null;
  let m: RegExpExecArray | null;
  const body = xml.replace(/^<\?xml[^>]*\?>/, '');
  while ((m = re.exec(body))) {
    const [, close, name, attrText, self] = m;
    if (close) { stack.pop(); continue; }
    const attrs: Attrs = [];
    const ar = /([^\s=]+)="([^"]*)"/g; let a: RegExpExecArray | null;
    while ((a = ar.exec(attrText))) attrs.push([a[1], un(a[2])]);
    const n: Node = { name, attrs, children: [] };
    if (stack.length) stack[stack.length - 1].children.push(n); else root = n;
    if (!self) stack.push(n);
  }
  if (!root) throw new Error('Empty XML');
  return root;
}

export function cadenaOriginal(xml: string): string {
  const root = parse(xml);
  const out: string[] = [];
  const attr = (n: Node, k: string) => { const v = n.attrs.find(([x]) => x === k)?.[1]; return v == null ? null : String(v); };
  const put = (n: Node) => {
    for (const k of ORDER[n.name] || []) { const v = attr(n, k); if (v != null && v !== '') out.push(norm(v)); }
  };
  const kids = (n: Node, name: string) => n.children.filter((c) => c.name === name);
  const walkAll = (n: Node) => { put(n); n.children.forEach(walkAll); };

  put(root);
  for (const n of kids(root, 'cfdi:InformacionGlobal')) put(n);
  for (const n of kids(root, 'cfdi:CfdiRelacionados')) walkAll(n);
  for (const n of kids(root, 'cfdi:Emisor')) put(n);
  for (const n of kids(root, 'cfdi:Receptor')) put(n);
  for (const cs of kids(root, 'cfdi:Conceptos')) for (const c of kids(cs, 'cfdi:Concepto')) {
    put(c);
    for (const imp of kids(c, 'cfdi:Impuestos')) {
      for (const t of kids(imp, 'cfdi:Traslados')) kids(t, 'cfdi:Traslado').forEach(put);
      for (const r of kids(imp, 'cfdi:Retenciones')) kids(r, 'cfdi:Retencion').forEach(put);
    }
  }
  for (const imp of kids(root, 'cfdi:Impuestos')) {
    for (const r of kids(imp, 'cfdi:Retenciones')) for (const x of kids(r, 'cfdi:Retencion')) { out.push(norm(attr(x, 'Impuesto')!)); out.push(norm(attr(x, 'Importe')!)); }
    const tr = attr(imp, 'TotalImpuestosRetenidos'); if (tr) out.push(tr);
    for (const t of kids(imp, 'cfdi:Traslados')) for (const x of kids(t, 'cfdi:Traslado')) {
      for (const k of ['Base', 'Impuesto', 'TipoFactor', 'TasaOCuota', 'Importe']) { const v = attr(x, k); if (v) out.push(norm(v)); }
    }
    const tt = attr(imp, 'TotalImpuestosTrasladados'); if (tt) out.push(tt);
  }
  for (const comp of kids(root, 'cfdi:Complemento')) for (const p of kids(comp, 'pago20:Pagos')) {
    put(p);
    for (const t of kids(p, 'pago20:Totales')) put(t);
    for (const pg of kids(p, 'pago20:Pago')) {
      put(pg);
      for (const d of kids(pg, 'pago20:DoctoRelacionado')) {
        put(d);
        for (const imp of kids(d, 'pago20:ImpuestosDR')) {
          for (const r of kids(imp, 'pago20:RetencionesDR')) kids(r, 'pago20:RetencionDR').forEach(put);
          for (const t of kids(imp, 'pago20:TrasladosDR')) kids(t, 'pago20:TrasladoDR').forEach(put);
        }
      }
      for (const imp of kids(pg, 'pago20:ImpuestosP')) {
        for (const r of kids(imp, 'pago20:RetencionesP')) kids(r, 'pago20:RetencionP').forEach(put);
        for (const t of kids(imp, 'pago20:TrasladosP')) kids(t, 'pago20:TrasladoP').forEach(put);
      }
    }
  }
  return `||${out.join('|')}||`;
}

// Builds the XML, signs its cadena original and puts the seal in
export function signComprobante(c: Comprobante, sign: (cadena: string) => string): { xml: string; cadena: string; sello: string } {
  const unsigned = toXml(c, '');
  const cadena = cadenaOriginal(unsigned);
  const sello = sign(cadena);
  return { xml: toXml(c, sello), cadena, sello };
}

// ------------------------------------------------------------------ the printed QR (Anexo 20, apartado D)
export function satQrUrl(p: { uuid: string; emisorRfc: string; receptorRfc: string; total: number; sello: string }): string {
  const enc = (s: string) => s.replace(/&/g, '&amp;').replace(/Ñ/g, '%C3%91').replace(/ñ/g, '%C3%B1');
  return `https://verificacfdi.facturaelectronica.sat.gob.mx/default.aspx?id=${p.uuid.toUpperCase()}&re=${enc(p.emisorRfc)}&rr=${enc(p.receptorRfc)}&tt=${p.total.toFixed(6)}&fe=${p.sello.slice(-8)}`;
}
