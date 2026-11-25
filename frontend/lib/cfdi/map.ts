import { totals } from './build';
import type { Comprobante, Concepto, DoctoRelacionado, Tax } from './build';
import { isPersonaMoral, RFC_EXTRANJERO, RFC_PUBLICO, RFC_RE } from './catalogs';

// Turns the rows einvoice.cfdi_srv_source returns into a CFDI 4.0 model: an invoice (Ingreso), a
// credit note (Egreso, related with TipoRelacion 01) or a payment receipt (Pagos 2.0, for an invoice
// stamped as PPD). Rules from the Anexo 20 filling guide (Guía de llenado CFDI 4.0 and Pagos 2.0).
// Server only.

export class BuildError extends Error {
  problems: string[];
  constructor(problems: string[]) { super(problems.join(' ')); this.problems = problems; }
}

export type Settings = {
  rfc: string | null; legal_name: string | null; regime: string | null; postal_code: string | null; serie: string | null;
  default_product_code: string | null; default_unit: string | null; default_forma_pago: string | null; timezone: string | null;
};
export type Buyer = {
  rfc: string | null; name: string | null; postal_code: string | null; regime: string | null; uso_cfdi: string | null;
  country: string | null; tax_id: string | null;
};
export type Line = {
  description: string; quantity: number; unit_price: number; discount?: number | null; tax_rate?: number | null; tax_name?: string | null;
  product_code?: string | null; unit_code?: string | null; objeto_imp?: string | null; ieps_rate?: number | null; item_code?: string | null;
};
export type Original = { uuid: string; serie: string | null; folio: string | null; metodo_pago: string | null; forma_pago: string | null; total: number; currency: string; tipo_cambio: number | null };
export type Source = {
  doc: { source_type: 'invoice' | 'credit_note' | 'payment'; options: Record<string, any> };
  settings: Settings;
  buyer: Buyer;
  invoice: { number: string; date: string; currency: string | null; exchange_rate: number | null; subtotal: number; tax: number; total: number; lines: Line[] };
  credit_note?: { number: string; date: string; amount: number; tax: number; reason: string | null } | null;
  payment?: { date: string; amount: number; reference: string | null; exchange_rate: number | null; paid_before: number; earlier_receipts: number } | null;
  original?: Original | null;
};

const r2 = (v: number) => Math.round((v + Number.EPSILON * Math.sign(v)) * 100) / 100;
const r6 = (v: number) => Math.round(v * 1e6) / 1e6;
const clean = (s: string | null | undefined) => String(s ?? '').replace(/[\u0000-\u001f]/g, ' ').replace(/\s+/g, ' ').trim();
const KNOWN_IVA = [0.16, 0.08, 0];

// Local time where the invoice is issued (Fecha must be the issuing place's time and within 72 hours of stamping)
export function localNow(timezone: string | null, at = new Date()): string {
  const p = new Intl.DateTimeFormat('en-CA', { timeZone: timezone || 'America/Mexico_City', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit', hourCycle: 'h23' })
    .formatToParts(at).reduce((o, x) => ({ ...o, [x.type]: x.value }), {} as Record<string, string>);
  return `${p.year}-${p.month}-${p.day}T${p.hour}:${p.minute}:${p.second}`;
}

function issuer(s: Settings, problems: string[]) {
  const rfc = clean(s.rfc).toUpperCase();
  if (!RFC_RE.test(rfc)) problems.push('Add the company RFC on the CFDI page (12 characters for a company, 13 for an individual).');
  if (!clean(s.legal_name)) problems.push('Add the company name exactly as it appears on its Constancia de Situación Fiscal, without the legal form (for example without "SA de CV").');
  if (!/^[0-9]{3}$/.test(s.regime || '')) problems.push('Choose the company tax regime (régimen fiscal).');
  if (!/^[0-9]{5}$/.test(s.postal_code || '')) problems.push('Add the postal code of the place the invoices are issued from (lugar de expedición).');
  return { rfc, nombre: clean(s.legal_name).toUpperCase(), regimenFiscal: s.regime || '' };
}

function receiver(b: Buyer, s: Settings, uso: string | null, problems: string[], date: string) {
  const rfc = clean(b.rfc).toUpperCase() || (b.country && b.country !== 'MX' ? RFC_EXTRANJERO : RFC_PUBLICO);
  if (rfc === RFC_PUBLICO) {
    // Sale to the general public: the guide's fixed values plus InformacionGlobal
    return {
      receptor: { rfc, nombre: 'PUBLICO EN GENERAL', domicilioFiscal: s.postal_code || '', regimenFiscal: '616', usoCFDI: 'S01' },
      global: { periodicidad: '01', meses: date.slice(5, 7), anio: Number(date.slice(0, 4)) }
    };
  }
  if (rfc === RFC_EXTRANJERO) {
    if (!/^[A-Z]{3}$/.test(clean(b.country).toUpperCase()) || !clean(b.tax_id)) problems.push('For a foreign customer add their country (3-letter code, for example USA) and their foreign tax ID.');
    return {
      receptor: { rfc, nombre: clean(b.name).toUpperCase(), domicilioFiscal: s.postal_code || '', residenciaFiscal: clean(b.country).toUpperCase(), numRegIdTrib: clean(b.tax_id), regimenFiscal: '616', usoCFDI: 'S01' },
      global: null
    };
  }
  if (!RFC_RE.test(rfc)) problems.push(`The customer RFC "${rfc}" doesn't look right.`);
  if (!clean(b.name)) problems.push('Add the customer name exactly as on their Constancia de Situación Fiscal.');
  if (!/^[0-9]{5}$/.test(b.postal_code || '')) problems.push('Add the customer’s tax postal code (from their Constancia de Situación Fiscal).');
  if (!/^[0-9]{3}$/.test(b.regime || '')) problems.push('Choose the customer’s tax regime.');
  const usoCFDI = uso || b.uso_cfdi || (isPersonaMoral(rfc) ? 'G03' : 'G03');
  return { receptor: { rfc, nombre: clean(b.name).toUpperCase(), domicilioFiscal: b.postal_code || '', regimenFiscal: b.regime || '', usoCFDI }, global: null };
}

// Lines of an invoice as CFDI concepts with IVA (and IEPS when the item has a rate)
export function conceptos(src: Source, problems: string[]): Concepto[] {
  const s = src.settings;
  return src.invoice.lines.map((l, i) => {
    const qty = Number(l.quantity) || 0, price = Number(l.unit_price) || 0;
    const importe = r2(qty * price), descuento = r2(Math.max(0, Number(l.discount) || 0));
    const base = r2(importe - descuento);
    const code = clean(l.product_code) || clean(s.default_product_code) || '01010101';
    if (!/^[0-9]{8}$/.test(code)) problems.push(`Line ${i + 1}: the SAT product code must be 8 digits.`);
    const unitCode = (clean(l.unit_code) || clean(s.default_unit) || 'H87').toUpperCase();
    const exempt = /exent|exempt/i.test(l.tax_name || '');
    const hasTax = l.tax_rate != null || exempt;
    const objetoImp = clean(l.objeto_imp) || (hasTax ? '02' : '01');
    const traslados: Tax[] = [];
    if (objetoImp === '02') {
      let ivaBase = base;
      if (l.ieps_rate) {
        const t = r6(Number(l.ieps_rate) / 100);
        const imp = r2(base * t);
        traslados.push({ base, impuesto: '003', tipoFactor: 'Tasa', tasaOCuota: t, importe: imp });
        ivaBase = r2(base + imp);
      }
      if (exempt) traslados.push({ base: ivaBase, impuesto: '002', tipoFactor: 'Exento' });
      else {
        const t = r6(Number(l.tax_rate ?? 16) / 100);
        if (!KNOWN_IVA.some((k) => Math.abs(k - t) < 1e-9)) problems.push(`Line ${i + 1}: IVA is 16%, 8% (northern and southern border region) or 0%; this line has ${Number(l.tax_rate)}%.`);
        traslados.unshift({ base: ivaBase, impuesto: '002', tipoFactor: 'Tasa', tasaOCuota: t, importe: r2(ivaBase * t) });
      }
    }
    return {
      claveProdServ: code, noIdentificacion: clean(l.item_code) || null, cantidad: qty, claveUnidad: unitCode, unidad: null,
      descripcion: clean(l.description).slice(0, 1000) || 'Producto', valorUnitario: price, importe, descuento: descuento || null,
      objetoImp, traslados: traslados.sort((a, b) => (a.impuesto === '002' ? -1 : 0) - (b.impuesto === '002' ? -1 : 0)), retenciones: []
    };
  });
}

function sums(cs: Concepto[]) {
  const t = totals(cs);
  const subTotal = r2(cs.reduce((s, c) => s + c.importe, 0));
  const descuento = r2(cs.reduce((s, c) => s + (c.descuento || 0), 0));
  const total = r2(subTotal - descuento + (t.totalTrasladados || 0) - (t.totalRetenidos || 0));
  return { subTotal, descuento, total, t };
}

type Cert = { number: string; certificate: string };

export function invoiceModel(src: Source, cert: Cert, fecha: string): Comprobante {
  const problems: string[] = [];
  const o = src.doc.options || {};
  const emisor = issuer(src.settings, problems);
  const { receptor, global } = receiver(src.buyer, src.settings, o.uso_cfdi || null, problems, src.invoice.date);
  const cs = conceptos(src, problems);
  if (!cs.length) problems.push('The invoice has no lines.');
  const { subTotal, descuento, total } = sums(cs);
  if (Math.abs(total - Number(src.invoice.total)) > 0.05) {
    problems.push(`The invoice lines add up to ${total.toFixed(2)} with IVA, but the invoice total is ${Number(src.invoice.total).toFixed(2)}. Check the lines and tax rates.`);
  }
  const metodo: 'PUE' | 'PPD' = o.metodo_pago === 'PPD' ? 'PPD' : 'PUE';
  const forma = metodo === 'PPD' ? '99' : (o.forma_pago && o.forma_pago !== '99' ? o.forma_pago : src.settings.default_forma_pago && src.settings.default_forma_pago !== '99' ? src.settings.default_forma_pago : '03');
  const moneda = (src.invoice.currency || 'MXN').toUpperCase();
  if (moneda !== 'MXN' && !src.invoice.exchange_rate) problems.push(`Add the exchange rate for ${moneda} to MXN on the invoice.`);
  if (problems.length) throw new BuildError(problems);
  return {
    serie: src.settings.serie || null, folio: src.invoice.number.slice(-40), fecha, formaPago: forma, noCertificado: cert.number, certificado: cert.certificate,
    subTotal, descuento: descuento || null, moneda, tipoCambio: moneda === 'MXN' ? null : Number(src.invoice.exchange_rate), total, tipo: 'I',
    exportacion: o.exportacion || '01', metodoPago: metodo, lugarExpedicion: src.settings.postal_code!,
    informacionGlobal: global, emisor, receptor, conceptos: cs,
    relacionados: o.replaces_uuid ? [{ tipoRelacion: '04', uuids: [String(o.replaces_uuid)] }] : []
  };
}

// Credit note: one concept for the returned or discounted amount, related to the stamped invoice
export function creditNoteModel(src: Source, cert: Cert, fecha: string): Comprobante {
  const problems: string[] = [];
  const cn = src.credit_note!, orig = src.original;
  if (!orig?.uuid) problems.push('Stamp the original invoice first. A credit note must point to the invoice’s UUID.');
  const o = src.doc.options || {};
  const emisor = issuer(src.settings, problems);
  const { receptor, global } = receiver(src.buyer, src.settings, 'G02', problems, cn.date);
  const gross = r2(Number(cn.amount)), tax = r2(Number(cn.tax) || 0), base = r2(gross - tax);
  const t = base > 0 ? r6(tax / base) : 0;
  const rateIva = KNOWN_IVA.find((k) => Math.abs(k - t) < 0.002);
  if (tax > 0 && rateIva == null) problems.push(`The credit note tax (${tax.toFixed(2)} on ${base.toFixed(2)}) is not 16%, 8% or 0% IVA.`);
  const c: Concepto = {
    claveProdServ: '84111506', cantidad: 1, claveUnidad: 'ACT', descripcion: clean(`Devolución, descuento o bonificación${cn.reason ? ': ' + cn.reason : ''}`).slice(0, 1000),
    valorUnitario: base, importe: base, objetoImp: tax > 0 || o.iva_rate != null ? '02' : '01',
    traslados: tax > 0 ? [{ base, impuesto: '002', tipoFactor: 'Tasa', tasaOCuota: rateIva ?? 0.16, importe: r2(base * (rateIva ?? 0.16)) }] : [], retenciones: []
  };
  const { subTotal, total } = sums([c]);
  if (Math.abs(total - gross) > 0.02) problems.push(`The credit note works out to ${total.toFixed(2)} but its amount is ${gross.toFixed(2)}.`);
  if (problems.length) throw new BuildError(problems);
  const forma = o.forma_pago || (orig!.forma_pago && orig!.forma_pago !== '99' ? orig!.forma_pago : '17');
  const moneda = (orig!.currency || src.invoice.currency || 'MXN').toUpperCase();
  return {
    serie: src.settings.serie ? `${src.settings.serie}NC`.slice(0, 25) : 'NC', folio: cn.number.slice(-40), fecha, formaPago: forma,
    noCertificado: cert.number, certificado: cert.certificate, subTotal, moneda, tipoCambio: moneda === 'MXN' ? null : Number(orig!.tipo_cambio || src.invoice.exchange_rate),
    total, tipo: 'E', exportacion: '01', metodoPago: 'PUE', lugarExpedicion: src.settings.postal_code!, informacionGlobal: global,
    relacionados: [{ tipoRelacion: '01', uuids: [orig!.uuid] }], emisor, receptor, conceptos: [c]
  };
}

// Payment receipt (Pagos 2.0) for one payment against an invoice stamped PPD
export function paymentModel(src: Source, cert: Cert, fecha: string): Comprobante {
  const problems: string[] = [];
  const p = src.payment!, orig = src.original;
  if (!orig?.uuid) problems.push('Stamp the invoice first. A payment receipt points to the invoice’s UUID.');
  else if (orig.metodo_pago !== 'PPD') problems.push('This invoice was stamped as paid in full (PUE), so its payments need no payment receipt.');
  const o = src.doc.options || {};
  const emisor = issuer(src.settings, problems);
  const { receptor } = receiver(src.buyer, src.settings, 'CP01', problems, p.date);
  receptor.usoCFDI = 'CP01';
  // The invoice's own taxes, to split them in proportion to what was paid
  const cs = conceptos(src, problems);
  const { total, t } = sums(cs);
  const docTotal = orig ? r2(Number(orig.total)) : total;
  const saldoAnt = r2(docTotal - (Number(p.paid_before) || 0));
  const pagado = r2(Number(p.amount));
  if (pagado <= 0) problems.push('The payment amount must be more than zero.');
  if (pagado - saldoAnt > 0.01) problems.push(`The payment (${pagado.toFixed(2)}) is more than what was still owed on the invoice (${saldoAnt.toFixed(2)}).`);
  if (problems.length) throw new BuildError(problems);
  const share = docTotal ? pagado / docTotal : 0;
  const trasladosDR: Tax[] = t.traslados.map((g) => {
    const base = r2(g.base * share);
    return g.tipoFactor === 'Exento' ? { base, impuesto: g.impuesto, tipoFactor: 'Exento' as const }
      : { base, impuesto: g.impuesto, tipoFactor: g.tipoFactor, tasaOCuota: g.tasaOCuota, importe: r2(base * (g.tasaOCuota ?? 0)) };
  });
  const moneda = (orig!.currency || 'MXN').toUpperCase();
  const dr: DoctoRelacionado = {
    idDocumento: orig!.uuid, serie: orig!.serie, folio: orig!.folio, monedaDR: moneda, equivalenciaDR: 1,
    numParcialidad: (Number(p.earlier_receipts) || 0) + 1, impSaldoAnt: saldoAnt, impPagado: pagado, impSaldoInsoluto: r2(saldoAnt - pagado),
    objetoImpDR: trasladosDR.length ? '02' : '01', trasladosDR, retencionesDR: []
  };
  return {
    serie: src.settings.serie ? `${src.settings.serie}P`.slice(0, 25) : 'P', folio: null, fecha, noCertificado: cert.number, certificado: cert.certificate,
    subTotal: 0, moneda: 'XXX', total: 0, tipo: 'P', exportacion: '01', lugarExpedicion: src.settings.postal_code!, emisor, receptor,
    conceptos: [{ claveProdServ: '84111506', cantidad: 1, claveUnidad: 'ACT', descripcion: 'Pago', valorUnitario: 0, importe: 0, objetoImp: '01', traslados: [], retenciones: [] }],
    pagos: [{
      fechaPago: `${p.date.slice(0, 10)}T12:00:00`, formaDePagoP: o.forma_pago && o.forma_pago !== '99' ? o.forma_pago : '03', monedaP: moneda,
      tipoCambioP: moneda === 'MXN' ? 1 : (p.exchange_rate || orig!.tipo_cambio || null), monto: pagado, numOperacion: clean(p.reference).slice(0, 100) || null, doctos: [dr]
    }]
  };
}

export function modelFor(src: Source, cert: Cert, fecha: string): Comprobante {
  if (src.doc.source_type === 'credit_note') return creditNoteModel(src, cert, fecha);
  if (src.doc.source_type === 'payment') return paymentModel(src, cert, fecha);
  return invoiceModel(src, cert, fecha);
}
