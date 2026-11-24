// CFDI 4.0 samples built by the real code path (lib/cfdi map -> build -> csd seal), for checking
// against SAT's official XSD and XSLT (validate.py) and for tests/cfdi.test.mts.
//
//   node --import ./frontend/tests/_alias.mjs scripts/cfdi/samples.mts <cer> <key> <password> <out dir>
//
// Use SAT's public test CSD (for example EKU9003173C9) or a throwaway certificate. Never a real CSD.
import { readFileSync, writeFileSync, mkdirSync } from 'fs';
import { join } from 'path';
import { signComprobante } from '@/lib/cfdi/build';
import { loadCsd, seal } from '@/lib/cfdi/csd';
import { modelFor } from '@/lib/cfdi/map';
import type { Source } from '@/lib/cfdi/map';
import { cancellationXml } from '@/lib/cfdi/cancel';

const settings = {
  rfc: 'EKU9003173C9', legal_name: 'ESCUELA KEMPER URGATE', regime: '601', postal_code: '42501', serie: 'F',
  default_product_code: '01010101', default_unit: 'H87', default_forma_pago: '03', timezone: 'America/Mexico_City'
};
const buyer = { rfc: 'URE180429TM6', name: 'UNIVERSIDAD ROBOTICA ESPAÑOLA', postal_code: '86991', regime: '601', uso_cfdi: 'G03', country: 'MX', tax_id: null };
const invoice = {
  number: 'INV-1001', date: '2026-11-20', currency: 'MXN', exchange_rate: null, subtotal: 2050, tax: 328, total: 2378,
  lines: [
    { description: 'Laptop stand, aluminium', quantity: 2, unit_price: 750, discount: 0, tax_rate: 16, product_code: '43211700', unit_code: 'H87', item_code: 'LS-01' },
    { description: 'Installation  service\n(2 hours)', quantity: 2, unit_price: 275, discount: 0, tax_rate: 16, product_code: '81111800', unit_code: 'E48' }
  ]
};
const ORIGINAL_UUID = 'A1B2C3D4-0000-4000-8000-1234567890AB';

export function sources(): Record<string, Source> {
  return {
    'invoice-pue': { doc: { source_type: 'invoice', options: { metodo_pago: 'PUE', forma_pago: '03' } }, settings, buyer, invoice },
    'invoice-ppd': { doc: { source_type: 'invoice', options: { metodo_pago: 'PPD' } }, settings, buyer, invoice },
    'invoice-public': { doc: { source_type: 'invoice', options: {} }, settings, buyer: { ...buyer, rfc: 'XAXX010101000', name: 'Walk-in', postal_code: null, regime: null }, invoice: { ...invoice,
      lines: [{ description: 'Café molido 1 kg', quantity: 3, unit_price: 200, discount: 30, tax_rate: 0, product_code: '50201706', unit_code: 'KGM' }], subtotal: 570, tax: 0, total: 570 } },
    'payment-ppd': { doc: { source_type: 'payment', options: { forma_pago: '03' } }, settings, buyer, invoice,
      payment: { date: '2026-11-21', amount: 1000, reference: 'SPEI 12345', exchange_rate: null, paid_before: 0, earlier_receipts: 0 },
      original: { uuid: ORIGINAL_UUID, serie: 'F', folio: 'INV-1001', metodo_pago: 'PPD', forma_pago: '99', total: 2378, currency: 'MXN', tipo_cambio: null } },
    'credit-note': { doc: { source_type: 'credit_note', options: {} }, settings, buyer, invoice,
      credit_note: { number: 'CN-0007', date: '2026-11-21', amount: 580, tax: 80, reason: 'Returned 1 stand & damaged box' },
      original: { uuid: ORIGINAL_UUID, serie: 'F', folio: 'INV-1001', metodo_pago: 'PUE', forma_pago: '03', total: 2378, currency: 'MXN', tipo_cambio: null } }
  };
}

export function buildAll(cer: Buffer, key: Buffer, password: string, fecha = '2026-11-21T10:30:00') {
  const csd = loadCsd(cer, key, password);
  const out: Record<string, { xml: string; cadena: string; sello: string }> = {};
  for (const [name, src] of Object.entries(sources())) {
    const model = modelFor(src, { number: csd.number, certificate: csd.certificateB64 }, fecha);
    out[name] = signComprobante(model, (c) => seal(c, csd.key));
  }
  const cancel = cancellationXml({ rfcEmisor: 'EKU9003173C9', fecha: '2026-11-21T11:00:00', folios: [{ uuid: ORIGINAL_UUID, motivo: '02' }] }, csd);
  return { csd, docs: out, cancel };
}

if (process.argv[1] && process.argv[1].endsWith('samples.mts')) {
  const [cer, key, pass, dir] = process.argv.slice(2);
  mkdirSync(dir, { recursive: true });
  const { docs, cancel } = buildAll(readFileSync(cer), readFileSync(key), pass);
  for (const [name, d] of Object.entries(docs)) {
    writeFileSync(join(dir, `${name}.xml`), d.xml);
    writeFileSync(join(dir, `${name}.cadena.txt`), d.cadena);
  }
  writeFileSync(join(dir, 'cancel.xml'), cancel);
  console.log(`Wrote ${Object.keys(docs).length + 1} files to ${dir}`);
}
