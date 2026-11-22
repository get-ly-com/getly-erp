import type { NextApiRequest, NextApiResponse } from 'next';
import { createSign, createVerify, X509Certificate } from 'crypto';
import { Canonical } from '@/lib/einvoiceDirect/etims';
import { cufeSelfTest } from '@/lib/dian/cufe';
import { buildInvoice, DianBuildError, DianBuyer, DianLine, fileName } from '@/lib/dian/invoice';
import { call, envelope, parse, zipBase64 } from '@/lib/dian/soap';
import { handle, HttpError, isUuid, srv, userClient } from '@/lib/zatca/server';

// Colombia DIAN (software propio), one action per call:
//   check   check the certificate and key belong together and the CUFE matches DIAN's worked example
//   send    build, sign and send one invoice: habilitación -> SendTestSetAsync (needs the test set id),
//           production -> SendBillSync
//   status  ask DIAN for the result of a test-set send (GetStatusZip)
// Demo companies never call DIAN. See lib/dian/* for the sources and what is not yet confirmed.

export const config = { maxDuration: 60 };

type S = Record<string, string | undefined>;
type Ctx = { profile: { environment: 'sandbox' | 'production'; status: string; settings: S }; secrets: Record<string, string | null>; is_demo: boolean; company: string };

const signerOf = (ctx: Ctx) => {
  const certPem = ctx.secrets.cert_pem; const keyPem = ctx.secrets.key_pem;
  if (!certPem || !keyPem) throw new HttpError(400, 'Add the signing certificate and its private key (PEM) first');
  try {
    const sig = createSign('RSA-SHA256').update('check').sign(keyPem);
    if (!createVerify('RSA-SHA256').update('check').verify(new X509Certificate(certPem).publicKey, sig)) throw new Error('mismatch');
  } catch { throw new HttpError(400, 'The private key does not match the certificate, or one of them is not valid PEM'); }
  return { certPem, keyPem };
};

const bogotaNow = () => {
  const d = new Date(Date.now() - 5 * 3600 * 1000).toISOString();
  return { date: d.slice(0, 10), time: `${d.slice(11, 19)}-05:00` };
};

function buyerOf(src: Canonical & { customer_address?: string | null }): DianBuyer {
  const raw = String(src.customer_tax_number || src.buyer?.vat || '').toUpperCase().replace(/[\s.]/g, '');
  if (!raw) return null;
  const m = raw.match(/^(\d{5,15})-?(\d)?$/);
  if (!m) throw new DianBuildError('The customer’s NIT must be digits, optionally with the check digit (900123456-7).');
  return { idType: '31', id: m[1], dv: m[2], name: src.buyer?.name || 'Cliente', accountType: '1' };
}

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, action, invoice_id, submission_id } = req.body || {};
  if (!isUuid(tenant)) throw new HttpError(400, 'Choose a company first');
  const db = userClient(req);
  const ctx = await srv<Ctx>(db, 'srv_direct_context', { p_tenant: tenant, p_scheme: 'dian' });
  const s = ctx.profile.settings || {};
  const env: '1' | '2' = ctx.profile.environment === 'production' ? '1' : '2';
  cufeSelfTest();

  if (action === 'check') {
    if (!/^\d{5,15}$/.test(s.nit || '')) throw new HttpError(400, 'Add the company NIT (digits, without the check digit)');
    if (!ctx.is_demo) signerOf(ctx);
    await srv(db, 'srv_direct_setup', { p_tenant: tenant, p_scheme: 'dian', p_data: { status: 'ready', check: { ok: true, step: 'check',
      message: ctx.is_demo ? 'Demo company: nothing is sent to DIAN.' : 'Certificate and key match; CUFE check passed.', at: new Date().toISOString() } } });
    res.json({ ok: true, demo: ctx.is_demo });
    return;
  }

  if (action === 'status') {
    if (!isUuid(submission_id)) throw new HttpError(400, 'Choose a sent invoice');
    const sub = await srv<{ id: string; scheme: string; submission_id: string | null }>(db, 'srv_direct_get', { p_tenant: tenant, p_id: submission_id });
    if (sub.scheme !== 'dian' || !sub.submission_id) throw new HttpError(400, 'That record has no DIAN tracking id');
    const r = await call(env, 'GetStatusZip', envelope(env, 'GetStatusZip', [['trackId', sub.submission_id]], signerOf(ctx)));
    const p = parse(r.text);
    const status = p.valid ? 'valid' : p.statusCode === '98' || (!p.statusCode && !p.fault) ? 'submitted' : 'rejected';
    await srv(db, 'srv_direct_result', { p_tenant: tenant, p_id: sub.id, p_data: { status, response: { code: p.statusCode, description: p.description, http: r.status },
      errors: p.errors.map((e) => ({ code: (e.match(/Regla: ?([A-Z0-9a-z]+)/) || [])[1] || 'DIAN', message: e })) } });
    res.json({ status, description: p.description, errors: p.errors });
    return;
  }

  if (action !== 'send') throw new HttpError(400, 'Unknown action');
  if (!isUuid(invoice_id)) throw new HttpError(400, 'Choose an invoice');
  for (const k of ['nit', 'dv', 'legal_name', 'software_id', 'prefix', 'resolution', 'range_from', 'range_to', 'valid_from', 'valid_to', 'municipality_code', 'city', 'department', 'department_code', 'address_line']) {
    if (!s[k]) throw new HttpError(400, `Fill in "${k.replace(/_/g, ' ')}" in the DIAN settings first`);
  }
  if (env === '2' && !s.test_set_id) throw new HttpError(400, 'Add the TestSetId from the DIAN habilitación portal');
  const src = await srv<Canonical & { number: string; issue_date: string; customer_address?: string | null }>(db, 'srv_direct_source', { p_tenant: tenant, p_scheme: 'dian', p_invoice: invoice_id });
  if ((src.currency || 'COP') !== 'COP') throw new HttpError(400, 'DIAN invoices are in Colombian pesos (COP). Issue this invoice in COP.');
  const claimed = await srv<{ id: string; seq_no: number }>(db, 'srv_direct_claim', { p_tenant: tenant, p_scheme: 'dian', p_invoice: invoice_id, p_number: src.number, p_seq: true });

  try {
    const number = String(BigInt(s.range_from!) + BigInt(claimed.seq_no) - BigInt(1));
    const lines: DianLine[] = src.lines.map((l, i) => ({
      description: l.description, quantity: Number(l.quantity || 1), unitPrice: Number(l.unit_price || 0), net: Number(l.net_amount || 0),
      vatRate: ['E', 'Z', 'O'].includes(String(l.tax_category || '')) ? 0 : Number(l.tax_rate || 0), code: src.line_codes?.[i]?.item_id || undefined
    }));
    const now = bogotaNow();
    const signer = ctx.is_demo ? null : signerOf(ctx);
    if (!ctx.is_demo && (!ctx.secrets.software_pin || !ctx.secrets.technical_key)) throw new DianBuildError('Add the software PIN and the technical key (ClTec) of the numbering range first.');
    if (ctx.is_demo) {
      await srv(db, 'srv_direct_result', { p_tenant: tenant, p_id: claimed.id, p_data: { status: 'demo', payload: { number: `${s.prefix}${number}` } } });
      res.json({ status: 'demo', number: `${s.prefix}${number}` });
      return;
    }
    const built = buildInvoice(
      { number, issueDate: now.date, issueTime: now.time, paymentForm: '1', paymentMeans: s.payment_means || '10', lines },
      { nit: s.nit!, dv: s.dv!, legalName: s.legal_name!, tradeName: s.trade_name, accountType: (s.account_type === '2' ? '2' : '1'), taxLevel: s.tax_level || 'R-99-PN',
        municipalityCode: s.municipality_code!, city: s.city!, department: s.department!, departmentCode: s.department_code!, addressLine: s.address_line!, email: s.email },
      buyerOf(src),
      { prefix: s.prefix!, resolution: s.resolution!, from: s.range_from!, to: s.range_to!, validFrom: s.valid_from!, validTo: s.valid_to!, technicalKey: ctx.secrets.technical_key! },
      { softwareId: s.software_id!, pin: ctx.secrets.software_pin!, providerNit: s.provider_nit || s.nit!, providerDv: s.provider_dv || s.dv! },
      env, signer!);
    const year = Number(now.date.slice(0, 4));
    const xmlName = fileName('fv', s.nit!, year, claimed.seq_no);
    const zipName = fileName('z', s.nit!, year, claimed.seq_no);
    const content = zipBase64(xmlName, built.xml);
    const op = env === '2' ? 'SendTestSetAsync' as const : 'SendBillSync' as const;
    const params: [string, string][] = [['fileName', zipName], ['contentFile', content], ...(env === '2' ? [['testSetId', s.test_set_id!] as [string, string]] : [])];
    const r = await call(env, op, envelope(env, op, params, signer!));
    const p = parse(r.text);
    const status = env === '2' ? (p.zipKey ? 'submitted' : 'failed') : p.valid ? 'valid' : r.status >= 500 && !p.statusCode ? 'failed' : 'rejected';
    await srv(db, 'srv_direct_result', { p_tenant: tenant, p_id: claimed.id, p_data: {
      status, official_id: built.cufe, submission_id: p.zipKey, qr: built.qrUrl,
      payload: { id: built.id, file: xmlName, totals: built.totals, xml: built.xml.slice(0, 60000) },
      response: { code: p.statusCode, description: p.description, http: r.status, fault: p.fault },
      errors: p.errors.map((e) => ({ code: (e.match(/Regla: ?([A-Z0-9a-z]+)/) || [])[1] || 'DIAN', message: e }))
        .concat(p.fault ? [{ code: String(r.status), message: p.fault }] : [])
    } });
    if (status === 'valid' && ctx.profile.status !== 'active') await srv(db, 'srv_direct_setup', { p_tenant: tenant, p_scheme: 'dian', p_data: { status: 'active' } });
    res.json({ status, id: built.id, cufe: built.cufe, zip_key: p.zipKey, errors: p.errors, fault: p.fault });
  } catch (err: any) {
    if (err instanceof DianBuildError) {
      await srv(db, 'srv_direct_result', { p_tenant: tenant, p_id: claimed.id, p_data: { status: 'failed', errors: [{ code: 'build', message: err.message }] } });
      throw new HttpError(400, err.message);
    }
    throw err;
  }
});
