import type { NextApiRequest, NextApiResponse } from 'next';
import tls from 'tls';
import { Canonical } from '@/lib/einvoiceDirect/etims';
import { buildAlta, buildAnulacion, envelope, parseResponse, qrUrl, selfTest, send, VfBuildError, VfEnv, VfInvoice, VfLine, VfPrevious, VfSystem } from '@/lib/einvoiceDirect/verifactu';
import { handle, HttpError, isUuid, srv, userClient } from '@/lib/zatca/server';

// Spain AEAT VERI*FACTU, one action per call:
//   check   load the company's certificate (PKCS#12 + password), run the AEAT's own hash examples
//   send    send one invoice as an issue record (RegistroAlta) chained to the previous record
//   cancel  send a cancellation record (RegistroAnulacion) for an invoice already accepted
// Records go one at a time per company (einvoice.srv_vf_begin / srv_vf_commit hold the chain). Demo companies never
// call the AEAT. See lib/einvoiceDirect/verifactu.ts for the sources.

export const config = { maxDuration: 60 };

type Settings = { nif?: string; legal_name?: string; seal?: boolean; exempt_cause?: string; allow_simplified?: boolean };
type Ctx = { profile: { environment: VfEnv; status: string; settings: Settings; device: Record<string, any> }; secrets: Record<string, string | null>; is_demo: boolean; company: string };

// Get-ly as the software producer, named in every record (SistemaInformatico). Set on the server.
const system = (tenant: string): VfSystem => ({
  producerName: process.env.VERIFACTU_PRODUCER_NAME || 'Get-ly',
  ...(process.env.VERIFACTU_PRODUCER_NIF ? { producerNif: process.env.VERIFACTU_PRODUCER_NIF }
    : { producerOther: { country: process.env.VERIFACTU_PRODUCER_COUNTRY || 'GB', idType: '04', id: process.env.VERIFACTU_PRODUCER_ID || 'GETLY' } }),
  systemName: 'Get-ly', systemId: 'GL', version: process.env.VERIFACTU_VERSION || '1.0',
  installation: tenant.replace(/-/g, '').slice(0, 20).toUpperCase()
});

const certOf = (ctx: Ctx) => {
  const pfx = ctx.secrets.cert_pfx; const passphrase = ctx.secrets.cert_password || '';
  if (!pfx) throw new HttpError(400, 'Add the company’s certificate (.p12 or .pfx) first');
  const buf = Buffer.from(pfx, 'base64');
  try { tls.createSecureContext({ pfx: buf, passphrase }); } catch { throw new HttpError(400, 'The certificate or its password is wrong. Upload the .p12 file again and check the password.'); }
  return { pfx: buf, passphrase, seal: Boolean(ctx.profile.settings?.seal) };
};

// Group the invoice lines by VAT rate (a record carries up to 12 breakdown lines)
function linesOf(src: Canonical, exemptCause: string): VfLine[] {
  const groups = new Map<string, VfLine>();
  for (const l of src.lines) {
    const exempt = l.tax_category === 'E' || l.tax_category === 'Z' || l.tax_category === 'AE' || l.tax_category === 'K' || l.tax_category === 'G';
    if (l.tax_category === 'O') throw new VfBuildError('A line is outside the scope of VAT. Send that invoice outside VERI*FACTU or change the tax on the line.');
    const rate = exempt ? 0 : Number(l.tax_rate || 0);
    const key = exempt ? 'X' : String(rate);
    const g = groups.get(key) || { rate, base: 0, vat: 0, exempt: exempt ? exemptCause : null };
    g.base += Number(l.net_amount || 0);
    groups.set(key, g);
  }
  return Array.from(groups.values()).map((g) => ({ ...g, base: Math.round(g.base * 100) / 100, vat: g.exempt ? 0 : Math.round(g.base * g.rate) / 100 }));
}

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, action, invoice_id } = req.body || {};
  if (!isUuid(tenant)) throw new HttpError(400, 'Choose a company first');
  const db = userClient(req);
  const ctx = await srv<Ctx>(db, 'srv_direct_context', { p_tenant: tenant, p_scheme: 'verifactu' });
  const s = ctx.profile.settings || {};
  const env = ctx.profile.environment;
  selfTest();   // the AEAT's worked hash examples; a broken build never sends

  if (action === 'check') {
    if (!s.nif || !/^[A-Z0-9]{9}$/.test(s.nif)) throw new HttpError(400, 'Add the company’s NIF (9 letters or digits)');
    if (!ctx.is_demo) certOf(ctx);
    await srv(db, 'srv_direct_setup', { p_tenant: tenant, p_scheme: 'verifactu', p_data: { status: 'ready', check: { ok: true, step: 'check', message: ctx.is_demo ? 'Demo company: nothing is sent to the AEAT.' : 'Certificate loaded and hash checks passed.', at: new Date().toISOString() } } });
    res.json({ ok: true, demo: ctx.is_demo });
    return;
  }

  if (action !== 'send' && action !== 'cancel') throw new HttpError(400, 'Unknown action');
  if (!isUuid(invoice_id)) throw new HttpError(400, 'Choose an invoice');
  if (!s.nif || !s.legal_name) throw new HttpError(400, 'Add the company’s NIF and legal name first');
  const src = await srv<Canonical & { number: string; issue_date: string }>(db, 'srv_direct_source', { p_tenant: tenant, p_scheme: 'verifactu', p_invoice: invoice_id });
  if ((src.currency || 'EUR') !== 'EUR') throw new HttpError(400, 'VERI*FACTU records are in euros. Issue this invoice in EUR.');
  const cert = ctx.is_demo ? null : certOf(ctx);
  const claimed = await srv<{ id: string }>(db, 'srv_direct_claim', { p_tenant: tenant, p_scheme: 'verifactu', p_invoice: invoice_id, p_number: src.number, p_seq: false });

  const prev = await srv<VfPrevious>(db, 'srv_vf_begin', { p_tenant: tenant });
  let moved: VfPrevious = null;
  try {
    let built: { xml: string; huella: string; next: NonNullable<VfPrevious>; total?: string };
    let total = 0;
    if (action === 'send') {
      const buyerNif = String(src.customer_tax_number || src.buyer?.vat || '').toUpperCase().replace(/^ES/, '').replace(/[^A-Z0-9]/g, '');
      const lines = linesOf(src, s.exempt_cause || 'E1');
      total = lines.reduce((a, l) => a + l.base + l.vat, 0);
      const simplified = !buyerNif;
      if (simplified && !s.allow_simplified) throw new VfBuildError('The customer has no NIF. Add it, or allow simplified invoices (F2) in the VERI*FACTU settings.');
      const inv: VfInvoice = {
        nif: s.nif!, issuerName: s.legal_name!, number: src.number, issueDate: src.issue_date, type: simplified ? 'F2' : 'F1',
        description: `Factura ${src.number}`, buyer: simplified ? null : { name: src.buyer?.name || 'Cliente', nif: buyerNif }, lines
      };
      built = buildAlta(inv, system(tenant), prev);
    } else {
      built = buildAnulacion({ nif: s.nif!, number: src.number, issueDate: src.issue_date }, system(tenant), prev);
    }
    const body = envelope({ name: s.legal_name!, nif: s.nif! }, [built.xml]);
    const qr = action === 'send' ? qrUrl(env, s.nif!, src.number, src.issue_date, total) : null;

    if (ctx.is_demo) {
      await srv(db, 'srv_direct_result', { p_tenant: tenant, p_id: claimed.id, p_data: { status: 'demo', payload: { huella: built.huella, action }, qr } });
      res.json({ status: 'demo', huella: built.huella, qr });
      return;
    }

    const r = await send(env, body, cert!);
    const parsed = parseResponse(r.text);
    const line = parsed.lines[0];
    const accepted = line?.state === 'Correcto' || line?.state === 'AceptadoConErrores';
    if (accepted) moved = built.next;
    const errors = parsed.fault ? [{ code: String(r.status), message: parsed.fault }]
      : line?.code ? [{ code: line.code, message: line.message || 'Rejected by the AEAT' }] : [];
    await srv(db, 'srv_direct_result', { p_tenant: tenant, p_id: claimed.id, p_data: {
      status: accepted ? (action === 'cancel' ? 'cancelled' : 'valid') : (parsed.fault || r.status >= 500 ? 'failed' : 'rejected'),
      payload: { huella: built.huella, action, record: built.xml.slice(0, 50000) },
      official_id: parsed.csv, qr, response: { sent: parsed.sent, state: line?.state || null, http: r.status }, errors
    } });
    res.json({ status: accepted ? 'accepted' : 'rejected', state: line?.state || null, csv: parsed.csv, qr, errors });
  } catch (err: any) {
    if (err instanceof VfBuildError) {
      await srv(db, 'srv_direct_result', { p_tenant: tenant, p_id: claimed.id, p_data: { status: 'failed', errors: [{ code: 'build', message: err.message }] } });
      throw new HttpError(400, err.message);
    }
    throw err;
  } finally {
    await srv(db, 'srv_vf_commit', { p_tenant: tenant, p_last: moved });
  }
});
