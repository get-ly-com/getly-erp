// The built-in test courier. No account and no network calls: rates are worked out from the weight,
// labels are a TEST page from our own /api/inventory/courier-label route, and tracking moves on with time
// (label made, then on its way after 5 minutes, out for delivery after 30, delivered after 60).
// Used by the tests and by anyone who wants to try the label flow before connecting a real courier.
import { randomInt } from 'node:crypto';
import { CarrierError } from './types';
import type { CarrierContext, CarrierProvider, LabelRef, Rate, RateRequest, TrackEvent, TrackResult } from './types';

export const TEST_SERVICES = {
  economy: { name: 'Economy', base: 2.95, perKg: 0.9, days: 5 },
  standard: { name: 'Standard', base: 3.5, perKg: 1.2, days: 3 },
  next_day: { name: 'Next day', base: 6.95, perKg: 1.8, days: 1 }
} as const;
export type TestService = keyof typeof TEST_SERVICES;

const RATE_ID = /^trate_(economy|standard|next_day)_(\d{1,7})_([A-Z]{3})_(\d)$/;
export const TEST_TRACKING = /^TEST\d{12}$/;

const totalKg = (req: RateRequest) => req.parcels.reduce((n, p) => n + Math.max(0, Number(p.weight_kg) || 0), 0);

export function testRates(req: RateRequest): Rate[] {
  const kg = totalKg(req);
  if (!(kg > 0)) throw new CarrierError('Weigh the cartons first', 400);
  const currency = /^[A-Z]{3}$/.test(String(req.currency || '')) ? String(req.currency) : 'USD';
  const pieces = Math.max(1, req.parcels.length);
  return (Object.keys(TEST_SERVICES) as TestService[]).map((code) => {
    const s = TEST_SERVICES[code];
    const cents = Math.round((s.base * pieces + s.perKg * kg) * 100);
    return { id: `trate_${code}_${cents}_${currency}_${s.days}`, carrier: 'Test courier', service: s.name, amount: cents / 100, currency, est_days: s.days, carrier_token: 'test_courier', shipment_id: null };
  });
}

export const testLabelUrl = (origin: string, tracking: string, service: TestService, zpl: boolean) =>
  `${origin.replace(/\/+$/, '')}/api/inventory/courier-label?n=${tracking}&s=${service}${zpl ? '&f=zpl' : ''}`;

// Where a test parcel is, from how long ago the label was made
export function testTracking(createdAt: string, now: Date = new Date()): TrackResult {
  const made = new Date(createdAt).getTime();
  if (!Number.isFinite(made)) return { status: 'unknown', events: [] };
  const minutes = (now.getTime() - made) / 60000;
  const at = (m: number) => new Date(made + m * 60000).toISOString();
  const steps: (TrackEvent & { after: number })[] = [
    { after: 0, status: 'pre_transit', detail: 'Label made, waiting for collection', location: 'Sender' },
    { after: 5, status: 'in_transit', detail: 'Collected and on its way', location: 'Test hub' },
    { after: 30, status: 'out_for_delivery', detail: 'Out for delivery', location: 'Local depot' },
    { after: 60, status: 'delivered', detail: 'Delivered', location: 'Recipient' }
  ];
  const done = steps.filter((s) => minutes >= s.after).map((s) => ({ status: s.status, detail: s.detail, location: s.location, occurred_at: at(s.after) }));
  const last = done[done.length - 1] || { status: 'pre_transit' as const, detail: 'Label made', location: null, occurred_at: at(0) };
  return { ...last, events: done.slice().reverse() };
}

export const testCourier: CarrierProvider = {
  code: 'test_courier',
  name: 'Test courier (built in)',
  needsSecret: false,

  async rates(_ctx: CarrierContext, req: RateRequest) {
    return testRates(req);
  },

  async createLabel(ctx, req) {
    const m = RATE_ID.exec(req.rateId);
    if (!m) throw new CarrierError('That rate has expired. Get rates again.', 400);
    const code = m[1] as TestService;
    const tracking = `TEST${String(randomInt(0, 1e6)).padStart(6, '0')}${String(randomInt(0, 1e6)).padStart(6, '0')}`;
    return {
      carrier: 'Test courier', service: TEST_SERVICES[code].name, amount: Number(m[2]) / 100, currency: m[3], est_days: Number(m[4]),
      tracking_number: tracking, tracking_url: null, label_url: testLabelUrl(ctx.origin, tracking, code, ctx.labelFormat === 'ZPLII'),
      label_format: ctx.labelFormat, provider_label_id: `tlabel_${tracking}`, provider_rate_id: req.rateId, provider_shipment_id: null, carrier_token: 'test_courier'
    };
  },

  async cancelLabel(_ctx, label: LabelRef) {
    if (!TEST_TRACKING.test(label.tracking_number)) throw new CarrierError('The test courier doesn’t know that label', 400);
    return { detail: 'Cancelled with the test courier' };
  },

  async track(ctx, label) {
    return testTracking(label.created_at, ctx.now || new Date());
  }
};

// ---------------------------------------------------------------- the TEST label itself
const pdfText = (s: string) => s.replace(/[^\x20-\x7e]/g, '?').replace(/([\\()])/g, '\\$1');

// A one-page 4x6 inch PDF with plain text. Hand-built so it needs no library.
export function testLabelPdf(lines: string[]): Buffer {
  const content = ['BT', '/F1 22 Tf', '24 390 Td', `(${pdfText(lines[0] || '')}) Tj`, '/F1 12 Tf']
    .concat(lines.slice(1).flatMap((line) => ['0 -26 Td', `(${pdfText(line)}) Tj`]))
    .concat(['ET', '2 w', '18 18 252 396 re S']).join('\n');
  const objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 288 432] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    `<< /Length ${Buffer.byteLength(content, 'latin1')} >>\nstream\n${content}\nendstream`
  ];
  let body = '%PDF-1.4\n';
  const offsets: number[] = [];
  objects.forEach((obj, i) => {
    offsets.push(Buffer.byteLength(body, 'latin1'));
    body += `${i + 1} 0 obj\n${obj}\nendobj\n`;
  });
  const xref = Buffer.byteLength(body, 'latin1');
  body += `xref\n0 ${objects.length + 1}\n0000000000 65535 f \n${offsets.map((o) => `${String(o).padStart(10, '0')} 00000 n \n`).join('')}`;
  body += `trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n${xref}\n%%EOF\n`;
  return Buffer.from(body, 'latin1');
}

export function testLabelZpl(tracking: string, service: string) {
  return `^XA^CF0,50^FO40,40^FDTEST LABEL^FS^CF0,30^FO40,110^FDNot for shipping^FS^FO40,160^FDTest courier ${service.replace(/[\^~]/g, '')}^FS`
    + `^BY3^FO40,230^BCN,120,Y,N,N^FD${tracking}^FS^XZ\n`;
}
