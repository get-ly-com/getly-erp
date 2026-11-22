import type { NextApiRequest, NextApiResponse } from 'next';
import { Canonical } from '@/lib/einvoiceDirect/etims';
import { buildInvoicesDoc, cancelInvoice, MdBuildError, MdEnv, MdLine, parseResponse, sendInvoices, testConnection } from '@/lib/einvoiceDirect/mydata';
import { handle, HttpError, isUuid, srv, userClient } from '@/lib/zatca/server';

// Greece AADE myDATA (ERP channel), one action per call:
//   check   call AADE with the company's user id and subscription key
//   send    send one invoice; keeps AADE's MARK, UID and QR link
//   cancel  cancel an accepted invoice by its MARK (submission_id = the sent record)
// Demo companies never call AADE. See lib/einvoiceDirect/mydata.ts for sources and what is not yet confirmed.

export const config = { maxDuration: 60 };

type Settings = { afm?: string; branch?: string; series?: string; payment_type?: string; exemption_category?: string; b2b_direct?: boolean };
type Ctx = { profile: { environment: MdEnv; status: string; settings: Settings }; secrets: Record<string, string | null>; is_demo: boolean; company: string };

const creds = (ctx: Ctx) => {
  const u = ctx.secrets.user_id; const k = ctx.secrets.subscription_key;
  if (!u || !k) throw new HttpError(400, 'Add the myDATA user name and subscription key first');
  return { u, k };
};

// The customer's country from their VAT number: a Greek ΑΦΜ is 9 digits, others start with the country code
function buyerOf(src: Canonical & { customer_address?: string | null }) {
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

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, action, invoice_id, submission_id } = req.body || {};
  if (!isUuid(tenant)) throw new HttpError(400, 'Choose a company first');
  const db = userClient(req);
  const ctx = await srv<Ctx>(db, 'srv_direct_context', { p_tenant: tenant, p_scheme: 'mydata' });
  const s = ctx.profile.settings || {};
  const env = ctx.profile.environment;
  const check = (ok: boolean, message: string, status?: string) => srv(db, 'srv_direct_setup', { p_tenant: tenant, p_scheme: 'mydata',
    p_data: { ...(status ? { status } : {}), check: { ok, step: 'check', message, at: new Date().toISOString() } } });

  if (action === 'check') {
    if (!/^\d{9}$/.test(s.afm || '')) throw new HttpError(400, 'Add the company’s ΑΦΜ (9 digits)');
    if (ctx.is_demo) { await check(true, 'Demo company: nothing is sent to AADE.', 'ready'); res.json({ ok: true, demo: true }); return; }
    const { u, k } = creds(ctx);
    const r = await testConnection(env, u, k);
    const ok = r.status === 200;
    await check(ok, ok ? 'AADE accepted the user name and subscription key.' : `AADE refused the connection (HTTP ${r.status}). Check the user name and subscription key, and that they are for the ${env === 'production' ? 'live' : 'test'} environment.`, ok ? 'ready' : undefined);
    res.json({ ok, status: r.status });
    return;
  }

  if (action === 'cancel') {
    if (!isUuid(submission_id)) throw new HttpError(400, 'Choose a sent invoice');
    const sub = await srv<{ id: string; scheme: string; status: string; official_id: string | null; environment: MdEnv }>(db, 'srv_direct_get', { p_tenant: tenant, p_id: submission_id });
    if (sub.scheme !== 'mydata') throw new HttpError(400, 'That record was not sent to myDATA');
    if (sub.status !== 'valid' || !sub.official_id) throw new HttpError(400, 'Only an invoice AADE accepted can be cancelled');
    if (ctx.is_demo) { await srv(db, 'srv_direct_result', { p_tenant: tenant, p_id: sub.id, p_data: { status: 'cancelled' } }); res.json({ status: 'cancelled', demo: true }); return; }
    const { u, k } = creds(ctx);
    const r = await cancelInvoice(sub.environment, u, k, sub.official_id);
    const p = parseResponse(r.text);
    const ok = p.status === 'Success';
    await srv(db, 'srv_direct_result', { p_tenant: tenant, p_id: sub.id, p_data: ok
      ? { status: 'cancelled', receipt: { cancellation_mark: p.cancellationMark } }
      : { errors: p.errors.length ? p.errors : [{ code: String(r.status), message: 'AADE did not accept the cancellation' }] } });
    res.json({ status: ok ? 'cancelled' : 'rejected', errors: p.errors });
    return;
  }

  if (action !== 'send') throw new HttpError(400, 'Unknown action');
  if (!isUuid(invoice_id)) throw new HttpError(400, 'Choose an invoice');
  if (!/^\d{9}$/.test(s.afm || '')) throw new HttpError(400, 'Add the company’s ΑΦΜ (9 digits) first');
  const src = await srv<Canonical & { number: string; issue_date: string; customer_address?: string | null }>(db, 'srv_direct_source', { p_tenant: tenant, p_scheme: 'mydata', p_invoice: invoice_id });
  if ((src.currency || 'EUR') !== 'EUR') throw new HttpError(400, 'Send invoices to myDATA in euros. Issue this invoice in EUR.');
  const claimed = await srv<{ id: string }>(db, 'srv_direct_claim', { p_tenant: tenant, p_scheme: 'mydata', p_invoice: invoice_id, p_number: src.number, p_seq: false });

  try {
    const buyer = buyerOf(src);
    const lines: MdLine[] = src.lines.map((l, i) => ({
      description: l.description, net: Number(l.net_amount || 0), rate: Number(l.tax_rate || 0),
      exempt: ['E', 'Z', 'AE', 'K', 'G'].includes(String(l.tax_category || '')) || Number(l.tax_rate || 0) === 0,
      goods: Boolean(src.line_codes?.[i]?.item_id)
    }));
    const built = buildInvoicesDoc({
      issuerVat: s.afm!, branch: Number(s.branch || 0), series: s.series || 'A', number: src.number, issueDate: src.issue_date, buyer, lines,
      paymentType: Number(s.payment_type || (buyer ? 5 : 3)), exemptionCategory: s.exemption_category ? Number(s.exemption_category) : undefined
    }, { b2b_direct: Boolean(s.b2b_direct) });

    if (ctx.is_demo) {
      await srv(db, 'srv_direct_result', { p_tenant: tenant, p_id: claimed.id, p_data: { status: 'demo', payload: { type: built.type, gross: built.gross } } });
      res.json({ status: 'demo', type: built.type });
      return;
    }
    const { u, k } = creds(ctx);
    const r = await sendInvoices(env, u, k, built.xml);
    const p = parseResponse(r.text);
    const ok = p.status === 'Success' && Boolean(p.mark);
    await srv(db, 'srv_direct_result', { p_tenant: tenant, p_id: claimed.id, p_data: {
      status: ok ? 'valid' : r.status >= 500 ? 'failed' : 'rejected',
      payload: { type: built.type, gross: built.gross, xml: built.xml.slice(0, 50000) },
      official_id: p.mark, long_id: p.uid, qr: p.qr, receipt: { authentication_code: p.auth }, response: { status: p.status, http: r.status },
      errors: ok ? [] : (p.errors.length ? p.errors : [{ code: String(r.status), message: p.status || 'AADE did not accept the invoice' }])
    } });
    if (ok && ctx.profile.status !== 'active') await srv(db, 'srv_direct_setup', { p_tenant: tenant, p_scheme: 'mydata', p_data: { status: 'active' } });
    res.json({ status: ok ? 'accepted' : 'rejected', mark: p.mark, qr: p.qr, errors: p.errors });
  } catch (err: any) {
    if (err instanceof MdBuildError) {
      await srv(db, 'srv_direct_result', { p_tenant: tenant, p_id: claimed.id, p_data: { status: 'failed', errors: [{ code: 'build', message: err.message }] } });
      throw new HttpError(400, err.message);
    }
    throw err;
  }
});
