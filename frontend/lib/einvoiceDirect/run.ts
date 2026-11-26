// Sending one document (invoice or credit note) to Spain (VERI*FACTU), Greece (myDATA) or Colombia (DIAN).
// Used by the "Send" buttons (pages/api/einvoice/{verifactu,mydata,dian}.ts) and by the automatic queue
// (pages/api/einvoice/direct-queue.ts, migration 1119), so both run exactly the same code. Server only.

import type { SupabaseClient } from '@supabase/supabase-js';
import { createSign, createVerify, X509Certificate } from 'crypto';
import tls from 'tls';
import { Canonical } from '@/lib/einvoiceDirect/etims';
import { buildAlta, envelope as vfEnvelope, parseResponse as vfParse, qrUrl as vfQr, selfTest, send as vfSend, VfBuildError, VfEnv, VfInvoice, VfLine, VfPrevious, VfSystem } from '@/lib/einvoiceDirect/verifactu';
import { buildInvoicesDoc, MdBuildError, MdEnv, MdLine, parseResponse as mdParse, sendInvoices } from '@/lib/einvoiceDirect/mydata';
import { cufeSelfTest } from '@/lib/dian/cufe';
import { buildInvoice, DianBuildError, DianBuyer, DianCredit, DianLine, fileName } from '@/lib/dian/invoice';
import { call as dianCall, envelope as dianEnvelope, parse as dianParse, zipBase64 } from '@/lib/dian/soap';
import { HttpError, srv } from '@/lib/zatca/server';

export type Scheme = 'verifactu' | 'mydata' | 'dian';
export type Ctx = { profile: { environment: 'sandbox' | 'production'; status: string; settings: Record<string, any> }; secrets: Record<string, string | null>; is_demo: boolean; company: string };
type Src = Canonical & { number: string; issue_date: string; customer_address?: string | null };
type CreditSrc = { id: string; number: string; date: string; amount: number; tax: number; reason: string | null; invoice_id: string; invoice_total: number; currency: string;
  original: { number: string; official_id: string | null; environment: string; payload: any; issue_date: string } };
export type Outcome = { status: string; [k: string]: any };

const isBuildError = (e: unknown) => e instanceof VfBuildError || e instanceof MdBuildError || e instanceof DianBuildError;
const nearest = (rate: number, allowed: number[]) => allowed.reduce((best, r) => (Math.abs(r - rate) < Math.abs(best - rate) ? r : best), allowed[0]);
/** A credit note in Get-ly holds a total and its tax; this splits it into one line at the nearest legal VAT rate */
const creditLine = (c: CreditSrc, allowed: number[]) => {
  const net = Math.round((Number(c.amount) - Number(c.tax)) * 100) / 100;
  const rate = net > 0 ? nearest(Number(c.tax) / net * 100, allowed) : 0;
  return { net, rate, vat: Math.round(net * rate) / 100 };
};

export const context = (db: SupabaseClient, tenant: string, scheme: Scheme) => srv<Ctx>(db, 'srv_direct_context', { p_tenant: tenant, p_scheme: scheme });

/** Send one document. creditId set = the credit note against invoiceId. Records the result on the submission row. */
export async function runDirect(db: SupabaseClient, tenant: string, scheme: Scheme, invoiceId: string, creditId: string | null = null, ctxIn?: Ctx): Promise<Outcome> {
  const ctx = ctxIn || await context(db, tenant, scheme);
  const src = await srv<Src>(db, 'srv_direct_source', { p_tenant: tenant, p_scheme: scheme, p_invoice: invoiceId });
  const credit = creditId ? await srv<CreditSrc>(db, 'srv_direct_credit_source', { p_tenant: tenant, p_scheme: scheme, p_credit: creditId }) : null;
  const number = credit ? credit.number : src.number;
  const claimed = await srv<{ id: string; seq_no: number | null }>(db, 'srv_direct_claim_doc', {
    p_tenant: tenant, p_scheme: scheme, p_invoice: invoiceId, p_credit: creditId, p_number: number, p_seq: scheme === 'dian' && !creditId   // credit notes keep their own number, not the invoice range
  });
  try {
    if (scheme === 'verifactu') return await spain(db, tenant, ctx, src, credit, claimed.id);
    if (scheme === 'mydata') return await greece(db, tenant, ctx, src, credit, claimed.id);
    return await colombia(db, tenant, ctx, src, credit, claimed);
  } catch (err: any) {
    const message = isBuildError(err) || err instanceof HttpError ? err.message : `Could not reach the tax authority: ${err?.message || err}`;
    await srv(db, 'srv_direct_result', { p_tenant: tenant, p_id: claimed.id, p_data: { status: 'failed', errors: [{ code: isBuildError(err) ? 'build' : 'send', message }] } });
    if (isBuildError(err)) throw new HttpError(400, err.message);
    throw err;
  }
}

// ---------------------------------------------------------------- Spain
const vfSystem = (tenant: string): VfSystem => ({
  producerName: process.env.VERIFACTU_PRODUCER_NAME || 'Get-ly',
  ...(process.env.VERIFACTU_PRODUCER_NIF ? { producerNif: process.env.VERIFACTU_PRODUCER_NIF }
    : { producerOther: { country: process.env.VERIFACTU_PRODUCER_COUNTRY || 'GB', idType: '04', id: process.env.VERIFACTU_PRODUCER_ID || 'GETLY' } }),
  systemName: 'Get-ly', systemId: 'GL', version: process.env.VERIFACTU_VERSION || '1.0', installation: tenant.replace(/-/g, '').slice(0, 20).toUpperCase()
});
export const vfCert = (ctx: Ctx) => {
  const pfx = ctx.secrets.cert_pfx; const passphrase = ctx.secrets.cert_password || '';
  if (!pfx) throw new HttpError(400, 'Add the company’s certificate (.p12 or .pfx) first');
  const buf = Buffer.from(pfx, 'base64');
  try { tls.createSecureContext({ pfx: buf, passphrase }); } catch { throw new HttpError(400, 'The certificate or its password is wrong. Upload the .p12 file again and check the password.'); }
  return { pfx: buf, passphrase, seal: Boolean(ctx.profile.settings?.seal) };
};
function vfLines(src: Src, exemptCause: string): VfLine[] {
  const groups = new Map<string, VfLine>();
  for (const l of src.lines) {
    if (l.tax_category === 'O') throw new VfBuildError('A line is outside the scope of VAT. Send that invoice outside VERI*FACTU or change the tax on the line.');
    const exempt = ['E', 'Z', 'AE', 'K', 'G'].includes(String(l.tax_category || ''));
    const rate = exempt ? 0 : Number(l.tax_rate || 0);
    const key = exempt ? 'X' : String(rate);
    const g = groups.get(key) || { rate, base: 0, vat: 0, exempt: exempt ? exemptCause : null };
    g.base += Number(l.net_amount || 0);
    groups.set(key, g);
  }
  return Array.from(groups.values()).map((g) => ({ ...g, base: Math.round(g.base * 100) / 100, vat: g.exempt ? 0 : Math.round(g.base * g.rate) / 100 }));
}
const vfBuyerNif = (src: Src) => String(src.customer_tax_number || src.buyer?.vat || '').toUpperCase().replace(/^ES/, '').replace(/[^A-Z0-9]/g, '');

async function spain(db: SupabaseClient, tenant: string, ctx: Ctx, src: Src, credit: CreditSrc | null, subId: string): Promise<Outcome> {
  selfTest();
  const s = ctx.profile.settings || {};
  const env = ctx.profile.environment as VfEnv;
  if (!s.nif || !s.legal_name) throw new VfBuildError('Add the company’s NIF and legal name first');
  if ((src.currency || 'EUR') !== 'EUR') throw new VfBuildError('VERI*FACTU records are in euros. Issue this invoice in EUR.');
  const buyerNif = vfBuyerNif(src);
  const simplified = !buyerNif;
  if (simplified && !s.allow_simplified) throw new VfBuildError('The customer has no NIF. Add it, or allow simplified invoices (F2) in the VERI*FACTU settings.');
  let inv: VfInvoice;
  if (credit) {
    const originalType = /<sf:TipoFactura>F2</.test(String(credit.original.payload?.record || '')) ? 'F2' : 'F1';
    const l = creditLine(credit, [21, 10, 4, 0]);
    inv = { nif: s.nif, issuerName: s.legal_name, number: credit.number, issueDate: credit.date, type: originalType === 'F2' ? 'R5' : 'R1', correctionKind: 'I',
      description: (credit.reason || `Abono de la factura ${credit.original.number}`).slice(0, 500),
      buyer: originalType === 'F2' ? null : { name: src.buyer?.name || 'Cliente', nif: buyerNif },
      corrected: [{ number: credit.original.number, issueDate: credit.original.issue_date }],
      lines: [{ rate: l.rate, base: -l.net, vat: -l.vat, exempt: l.rate === 0 ? (s.exempt_cause || 'E1') : null }] };
  } else {
    inv = { nif: s.nif, issuerName: s.legal_name, number: src.number, issueDate: src.issue_date, type: simplified ? 'F2' : 'F1',
      description: `Factura ${src.number}`, buyer: simplified ? null : { name: src.buyer?.name || 'Cliente', nif: buyerNif }, lines: vfLines(src, s.exempt_cause || 'E1') };
  }
  const cert = ctx.is_demo ? null : vfCert(ctx);
  const prev = await srv<VfPrevious>(db, 'srv_vf_begin', { p_tenant: tenant });
  let moved: VfPrevious = null;
  try {
    const built = buildAlta(inv, vfSystem(tenant), prev);
    const qr = vfQr(env, s.nif, inv.number, inv.issueDate, Number(built.total));
    if (ctx.is_demo) {
      await srv(db, 'srv_direct_result', { p_tenant: tenant, p_id: subId, p_data: { status: 'demo', payload: { huella: built.huella, type: inv.type }, qr } });
      return { status: 'demo', huella: built.huella, qr };
    }
    const r = await vfSend(env, vfEnvelope({ name: s.legal_name, nif: s.nif }, [built.xml]), cert!);
    const parsed = vfParse(r.text);
    const line = parsed.lines[0];
    const accepted = line?.state === 'Correcto' || line?.state === 'AceptadoConErrores';
    if (accepted) moved = built.next;
    const errors = parsed.fault ? [{ code: String(r.status), message: parsed.fault }] : line?.code ? [{ code: line.code, message: line.message || 'Rejected by the AEAT' }] : [];
    await srv(db, 'srv_direct_result', { p_tenant: tenant, p_id: subId, p_data: {
      status: accepted ? 'valid' : (parsed.fault || r.status >= 500 ? 'failed' : 'rejected'),
      payload: { huella: built.huella, type: inv.type, record: built.xml.slice(0, 50000) },
      official_id: parsed.csv, qr, response: { sent: parsed.sent, state: line?.state || null, http: r.status }, errors } });
    return { status: accepted ? 'accepted' : 'rejected', state: line?.state || null, csv: parsed.csv, qr, errors };
  } finally {
    await srv(db, 'srv_vf_commit', { p_tenant: tenant, p_last: moved });
  }
}

// ---------------------------------------------------------------- Greece
function mdBuyer(src: Src) {
  const raw = String(src.customer_tax_number || src.buyer?.vat || '').toUpperCase().replace(/[\s.-]/g, '');
  if (!raw) return null;
  const m = raw.match(/^([A-Z]{2})(.+)$/);
  const country = m ? (m[1] === 'EL' ? 'GR' : m[1]) : 'GR';
  const vat = m ? (country === 'GR' ? m[2] : raw) : raw;
  if (country === 'GR' && !/^\d{9}$/.test(vat)) throw new MdBuildError('The customer’s Greek tax number (ΑΦΜ) must be 9 digits.');
  const addr = String(src.customer_address || '');
  const pc = addr.match(/(\d{4,10})\s+([^,\n\d][^,\n]*)\s*$/);
  return { vat, country, name: src.buyer?.name || undefined, street: addr.split(/[\n,]/)[0]?.trim() || undefined, postalCode: pc?.[1], city: pc?.[2]?.trim() };
}
export const mdCreds = (ctx: Ctx) => {
  const u = ctx.secrets.user_id; const k = ctx.secrets.subscription_key;
  if (!u || !k) throw new HttpError(400, 'Add the myDATA user name and subscription key first');
  return { u, k };
};

async function greece(db: SupabaseClient, tenant: string, ctx: Ctx, src: Src, credit: CreditSrc | null, subId: string): Promise<Outcome> {
  const s = ctx.profile.settings || {};
  const env = ctx.profile.environment as MdEnv;
  if (!/^\d{9}$/.test(s.afm || '')) throw new MdBuildError('Add the company’s ΑΦΜ (9 digits) first');
  if ((src.currency || 'EUR') !== 'EUR') throw new MdBuildError('Send invoices to myDATA in euros. Issue this invoice in EUR.');
  const buyer = mdBuyer(src);
  let lines: MdLine[];
  if (credit) {
    const l = creditLine(credit, [24, 13, 6, 17, 9, 4, 0]);
    lines = [{ description: credit.reason || 'Credit', net: l.net, rate: l.rate, exempt: l.rate === 0, goods: true }];
  } else {
    lines = src.lines.map((l, i) => ({ description: l.description, net: Number(l.net_amount || 0), rate: Number(l.tax_rate || 0),
      exempt: ['E', 'Z', 'AE', 'K', 'G'].includes(String(l.tax_category || '')) || Number(l.tax_rate || 0) === 0, goods: Boolean(src.line_codes?.[i]?.item_id) }));
  }
  const built = buildInvoicesDoc({
    issuerVat: s.afm, branch: Number(s.branch || 0), series: credit ? (s.credit_series || 'C') : (s.series || 'A'), number: credit ? credit.number : src.number,
    issueDate: credit ? credit.date : src.issue_date, buyer, lines, paymentType: Number(s.payment_type || (buyer ? 5 : 3)),
    exemptionCategory: s.exemption_category ? Number(s.exemption_category) : undefined, credit: credit ? { mark: String(credit.original.official_id || '') } : null
  }, { b2b_direct: Boolean(s.b2b_direct) });
  if (ctx.is_demo) {
    await srv(db, 'srv_direct_result', { p_tenant: tenant, p_id: subId, p_data: { status: 'demo', payload: { type: built.type, gross: built.gross } } });
    return { status: 'demo', type: built.type };
  }
  const { u, k } = mdCreds(ctx);
  const r = await sendInvoices(env, u, k, built.xml);
  const p = mdParse(r.text);
  const ok = p.status === 'Success' && Boolean(p.mark);
  await srv(db, 'srv_direct_result', { p_tenant: tenant, p_id: subId, p_data: {
    status: ok ? 'valid' : r.status >= 500 ? 'failed' : 'rejected', payload: { type: built.type, gross: built.gross, xml: built.xml.slice(0, 50000) },
    official_id: p.mark, long_id: p.uid, qr: p.qr, receipt: { authentication_code: p.auth }, response: { status: p.status, http: r.status },
    errors: ok ? [] : (p.errors.length ? p.errors : [{ code: String(r.status), message: p.status || 'AADE did not accept the document' }]) } });
  if (ok && ctx.profile.status !== 'active') await srv(db, 'srv_direct_setup', { p_tenant: tenant, p_scheme: 'mydata', p_data: { status: 'active' } });
  return { status: ok ? 'accepted' : 'rejected', mark: p.mark, qr: p.qr, type: built.type, errors: p.errors };
}

// ---------------------------------------------------------------- Colombia
export const dianSigner = (ctx: Ctx) => {
  const certPem = ctx.secrets.cert_pem; const keyPem = ctx.secrets.key_pem;
  if (!certPem || !keyPem) throw new HttpError(400, 'Add the signing certificate and its private key (PEM) first');
  try {
    const sig = createSign('RSA-SHA256').update('check').sign(keyPem);
    if (!createVerify('RSA-SHA256').update('check').verify(new X509Certificate(certPem).publicKey, sig)) throw new Error('mismatch');
  } catch { throw new HttpError(400, 'The private key does not match the certificate, or one of them is not valid PEM'); }
  return { certPem, keyPem };
};
const bogotaNow = () => { const d = new Date(Date.now() - 5 * 3600 * 1000).toISOString(); return { date: d.slice(0, 10), time: `${d.slice(11, 19)}-05:00` }; };
function dianBuyer(src: Src): DianBuyer {
  const raw = String(src.customer_tax_number || src.buyer?.vat || '').toUpperCase().replace(/[\s.]/g, '');
  if (!raw) return null;
  const m = raw.match(/^(\d{5,15})-?(\d)?$/);
  if (!m) throw new DianBuildError('The customer’s NIT must be digits, optionally with the check digit (900123456-7).');
  return { idType: '31', id: m[1], dv: m[2], name: src.buyer?.name || 'Cliente', accountType: '1' };
}

async function colombia(db: SupabaseClient, tenant: string, ctx: Ctx, src: Src, credit: CreditSrc | null, claimed: { id: string; seq_no: number | null }): Promise<Outcome> {
  cufeSelfTest();
  const s = ctx.profile.settings || {};
  const env: '1' | '2' = ctx.profile.environment === 'production' ? '1' : '2';
  for (const k of ['nit', 'dv', 'legal_name', 'software_id', 'prefix', 'resolution', 'range_from', 'range_to', 'valid_from', 'valid_to', 'municipality_code', 'city', 'department', 'department_code', 'address_line']) {
    if (!s[k]) throw new DianBuildError(`Fill in "${k.replace(/_/g, ' ')}" in the DIAN settings first`);
  }
  if (env === '2' && !s.test_set_id) throw new DianBuildError('Add the TestSetId from the DIAN habilitación portal');
  if ((src.currency || 'COP') !== 'COP') throw new DianBuildError('DIAN invoices are in Colombian pesos (COP). Issue this invoice in COP.');
  // Invoices use the next number in the authorised range; credit notes their own Get-ly number (digits only, as DIAN requires)
  const seq = credit ? (Number(String(credit.number).replace(/\D/g, '').slice(-9)) || 1) : (claimed.seq_no || 1);
  const now = bogotaNow();
  if (ctx.is_demo) {
    const n = credit ? `${s.credit_prefix || 'NC'}${seq}` : `${s.prefix}${String(BigInt(s.range_from) + BigInt(seq) - BigInt(1))}`;
    await srv(db, 'srv_direct_result', { p_tenant: tenant, p_id: claimed.id, p_data: { status: 'demo', payload: { id: n } } });
    return { status: 'demo', number: n };
  }
  const signer = dianSigner(ctx);
  if (!ctx.secrets.software_pin || (!credit && !ctx.secrets.technical_key)) throw new DianBuildError('Add the software PIN and the technical key (ClTec) of the numbering range first.');
  let lines: DianLine[]; let dc: DianCredit | null = null; let number: string;
  if (credit) {
    const l = creditLine(credit, [19, 5, 0]);
    lines = [{ description: credit.reason || 'Nota crédito', quantity: 1, unitPrice: l.net, net: l.net, vatRate: l.rate }];
    const ref = credit.original;
    if (!ref.official_id || !ref.payload?.id) throw new DianBuildError('The original invoice has no CUFE from DIAN, so the credit note cannot refer to it.');
    const full = Number(credit.amount) >= Number(credit.invoice_total) - 0.005;
    dc = { reference: { id: ref.payload.id, cufe: ref.official_id, issueDate: String(ref.issue_date).slice(0, 10) }, responseCode: full ? '2' : '1', description: '' };
    number = `${s.credit_prefix || 'NC'}${seq}`;
  } else {
    lines = src.lines.map((l, i) => ({ description: l.description, quantity: Number(l.quantity || 1), unitPrice: Number(l.unit_price || 0), net: Number(l.net_amount || 0),
      vatRate: ['E', 'Z', 'O'].includes(String(l.tax_category || '')) ? 0 : Number(l.tax_rate || 0), code: src.line_codes?.[i]?.item_id || undefined }));
    number = String(BigInt(s.range_from) + BigInt(seq) - BigInt(1));
  }
  const built = buildInvoice(
    { number, issueDate: now.date, issueTime: now.time, paymentForm: '1', paymentMeans: s.payment_means || '10', lines },
    { nit: s.nit, dv: s.dv, legalName: s.legal_name, tradeName: s.trade_name, accountType: s.account_type === '2' ? '2' : '1', taxLevel: s.tax_level || 'R-99-PN',
      municipalityCode: s.municipality_code, city: s.city, department: s.department, departmentCode: s.department_code, addressLine: s.address_line, email: s.email },
    dianBuyer(src),
    { prefix: s.prefix, resolution: s.resolution, from: s.range_from, to: s.range_to, validFrom: s.valid_from, validTo: s.valid_to, technicalKey: ctx.secrets.technical_key || '' },
    { softwareId: s.software_id, pin: ctx.secrets.software_pin!, providerNit: s.provider_nit || s.nit, providerDv: s.provider_dv || s.dv },
    env, signer, new Date(), dc);
  const year = Number(now.date.slice(0, 4));
  const xmlName = fileName(credit ? 'nc' : 'fv', s.nit, year, seq);
  const zipName = fileName('z', s.nit, year, seq);
  const op = env === '2' ? 'SendTestSetAsync' as const : 'SendBillSync' as const;
  const params: [string, string][] = [['fileName', zipName], ['contentFile', zipBase64(xmlName, built.xml)], ...(env === '2' ? [['testSetId', s.test_set_id] as [string, string]] : [])];
  const r = await dianCall(env, op, dianEnvelope(env, op, params, signer));
  const p = dianParse(r.text);
  const status = env === '2' ? (p.zipKey ? 'submitted' : 'failed') : p.valid ? 'valid' : r.status >= 500 && !p.statusCode ? 'failed' : 'rejected';
  await srv(db, 'srv_direct_result', { p_tenant: tenant, p_id: claimed.id, p_data: {
    status, official_id: built.cufe, submission_id: p.zipKey, qr: built.qrUrl,
    payload: { id: built.id, kind: credit ? 'credit' : 'invoice', file: xmlName, totals: built.totals, xml: built.xml.slice(0, 60000) },
    response: { code: p.statusCode, description: p.description, http: r.status, fault: p.fault },
    errors: p.errors.map((e) => ({ code: (e.match(/Regla: ?([A-Z0-9a-z]+)/) || [])[1] || 'DIAN', message: e })).concat(p.fault ? [{ code: String(r.status), message: p.fault }] : []) } });
  if (status === 'valid' && ctx.profile.status !== 'active') await srv(db, 'srv_direct_setup', { p_tenant: tenant, p_scheme: 'dian', p_data: { status: 'active' } });
  return { status, id: built.id, cufe: built.cufe, zip_key: p.zipKey, errors: p.errors, fault: p.fault };
}

/** Ask DIAN for the result of a habilitación (test set) send */
export async function dianPoll(db: SupabaseClient, tenant: string, submissionId: string, ctxIn?: Ctx): Promise<Outcome> {
  const ctx = ctxIn || await context(db, tenant, 'dian');
  const env: '1' | '2' = ctx.profile.environment === 'production' ? '1' : '2';
  const sub = await srv<{ id: string; scheme: string; submission_id: string | null }>(db, 'srv_direct_get', { p_tenant: tenant, p_id: submissionId });
  if (sub.scheme !== 'dian' || !sub.submission_id) throw new HttpError(400, 'That record has no DIAN tracking id');
  const r = await dianCall(env, 'GetStatusZip', dianEnvelope(env, 'GetStatusZip', [['trackId', sub.submission_id]], dianSigner(ctx)));
  const p = dianParse(r.text);
  const status = p.valid ? 'valid' : p.statusCode === '98' || (!p.statusCode && !p.fault) ? 'submitted' : 'rejected';
  await srv(db, 'srv_direct_result', { p_tenant: tenant, p_id: sub.id, p_data: { status, response: { code: p.statusCode, description: p.description, http: r.status },
    errors: p.errors.map((e) => ({ code: (e.match(/Regla: ?([A-Z0-9a-z]+)/) || [])[1] || 'DIAN', message: e })) } });
  return { status, description: p.description, errors: p.errors };
}
