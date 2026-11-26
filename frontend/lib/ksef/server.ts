import type { SupabaseClient } from '@supabase/supabase-js';
import { HttpError, srv } from '../zatca/server';
import { InvoiceStatus, KsefClient, KsefEnvironment, KsefError, plainKsef } from './client';

// Sending one KSeF document and reading back what KSeF decided. Shared by /api/einvoice/ksef (a person
// pressing Send, Retry or Check) and /api/einvoice/ksef-queue (retries and status checks in the
// background). Every database call goes through the einvoice.srv_ksef_* functions, which need the
// server key; the company's KSeF token comes back only to this server code.
// Server only.

export type KsefContext = {
  settings: { environment: KsefEnvironment; nip: string; seller_name: string; address_l1: string; address_l2: string | null;
    email: string | null; phone: string | null; bank_account: string | null };
  is_demo: boolean;
  token: string | null;
};

export type Claimed = { id: string; environment: KsefEnvironment; status: string; xml: string; number: string;
  session_ref: string | null; invoice_ref: string | null; ksef_number: string | null; attempts: number; has_upo: boolean };

type Outcome = { status: 'processing' | 'accepted' | 'rejected' | 'failed'; ksef_number?: string | null; message: string };

const err = (code: string, message: string) => ({ code, message });

export async function signIn(ctx: KsefContext): Promise<KsefClient> {
  if (ctx.is_demo && ctx.settings.environment !== 'test') throw new HttpError(400, 'Demo companies can only use the KSeF test environment');
  if (!ctx.token) throw new KsefError(401, 'KSeF isn’t connected for this environment. Connect it with a KSeF token first.', { retryable: false });
  const client = new KsefClient(ctx.settings.environment);
  await client.authenticateWithToken(ctx.settings.nip, ctx.token);
  return client;
}

async function decide(db: SupabaseClient, tenant: string, client: KsefClient, doc: Claimed, sessionRef: string, st: InvoiceStatus, attempt: boolean): Promise<Outcome> {
  if (st.code === 200 && st.ksefNumber) {
    let upo: string | null = null;
    try { upo = await client.invoiceUpo(sessionRef, st.ksefNumber); } catch { /* not ready yet: the queue fetches it later */ }
    const message = `Accepted by KSeF. KSeF number ${st.ksefNumber}.`;
    await srv(db, 'srv_ksef_result', { p_tenant: tenant, p_doc: doc.id, p_data: {
      status: 'accepted', ksef_number: st.ksefNumber, acquired_at: st.acquisitionDate, upo_xml: upo, status_code: 200,
      message, errors: [], response: st.raw, attempt } });
    return { status: 'accepted', ksef_number: st.ksefNumber, message };
  }
  if (st.code >= 400) {
    const message = plainKsef({ status: 400, code: st.code, message: st.description, details: st.details });
    await srv(db, 'srv_ksef_result', { p_tenant: tenant, p_doc: doc.id, p_data: {
      status: 'rejected', status_code: st.code, message, errors: [err(String(st.code), [st.description, ...st.details].join(' '))], response: st.raw, attempt } });
    return { status: 'rejected', message };
  }
  const message = 'Sent. KSeF is still checking it; the status updates by itself within a few minutes.';
  await srv(db, 'srv_ksef_result', { p_tenant: tenant, p_doc: doc.id, p_data: { status: 'processing', status_code: st.code, message, response: st.raw, attempt } });
  return { status: 'processing', message };
}

// Sends a claimed document (or, when it was already sent, checks on it)
export async function processClaimed(db: SupabaseClient, tenant: string, ctx: KsefContext, doc: Claimed, opts: { waitMs?: number } = {}): Promise<Outcome> {
  const sending = !doc.invoice_ref;
  if (doc.environment !== ctx.settings.environment) {
    const message = `This was prepared for the KSeF ${doc.environment} environment, but the company now uses ${ctx.settings.environment}. Send it again.`;
    await srv(db, 'srv_ksef_result', { p_tenant: tenant, p_doc: doc.id, p_data: { status: 'rejected', message, errors: [err('ENVIRONMENT', message)] } });
    return { status: 'rejected', message };
  }
  let client: KsefClient;
  try {
    client = await signIn(ctx);
  } catch (e: any) {
    if (e instanceof HttpError) throw e;
    const message = e instanceof KsefError ? plainKsef(e) : 'KSeF sign-in failed.';
    await srv(db, 'srv_ksef_checked', { p_tenant: tenant, p_error: message });
    await srv(db, 'srv_ksef_result', { p_tenant: tenant, p_doc: doc.id, p_data: { status: 'failed', message, errors: [err(String(e?.code || e?.status || 'AUTH'), String(e?.message || e))], attempt: sending } });
    return { status: 'failed', message };
  }

  let sessionRef = doc.session_ref;
  let invoiceRef = doc.invoice_ref;
  try {
    if (sending) {
      const session = await client.openSession();
      sessionRef = session.referenceNumber;
      const sent = await client.sendInvoice(session, doc.xml);
      invoiceRef = sent.referenceNumber;
      // Record the reference numbers straight away, so a crash after this point never sends it twice
      await srv(db, 'srv_ksef_result', { p_tenant: tenant, p_doc: doc.id, p_data: {
        status: 'processing', session_ref: sessionRef, invoice_ref: invoiceRef, invoice_hash: sent.invoiceHash, attempt: true,
        message: 'Sent. KSeF is checking it.' } });
      const st = await client.waitForInvoice(sessionRef, invoiceRef, opts.waitMs ?? 15000);
      // One invoice per session: closing it starts the UPO
      await client.closeSession(sessionRef).catch(() => undefined);
      return await decide(db, tenant, client, doc, sessionRef, st, false);
    }
    if (doc.ksef_number && doc.status === 'accepted') {
      // Accepted earlier, only the UPO is missing
      try {
        const upo = await client.invoiceUpo(sessionRef!, doc.ksef_number);
        await srv(db, 'srv_ksef_result', { p_tenant: tenant, p_doc: doc.id, p_data: { status: 'accepted', upo_xml: upo } });
        return { status: 'accepted', ksef_number: doc.ksef_number, message: 'UPO received.' };
      } catch {
        return { status: 'accepted', ksef_number: doc.ksef_number, message: 'Accepted. The UPO receipt isn’t ready yet; it is fetched automatically.' };
      }
    }
    const st = await client.invoiceStatus(sessionRef!, invoiceRef!);
    return await decide(db, tenant, client, doc, sessionRef!, st, false);
  } catch (e: any) {
    const k = e instanceof KsefError ? e : new KsefError(0, String(e?.message || e));
    const message = plainKsef(k);
    // Refused outright while sending (not a network or KSeF-side problem): fix and send again
    const rejected = sending && !invoiceRef && !k.retryable && k.status !== 401 && k.status !== 403;
    await srv(db, 'srv_ksef_result', { p_tenant: tenant, p_doc: doc.id, p_data: {
      status: rejected ? 'rejected' : (invoiceRef ? (doc.status === 'accepted' ? 'accepted' : 'processing') : 'failed'),
      session_ref: sessionRef, invoice_ref: invoiceRef, status_code: k.code, message,
      errors: [err(String(k.code || k.status), [k.message, ...k.details].join(' '))], attempt: sending && !invoiceRef } });
    return { status: rejected ? 'rejected' : invoiceRef ? 'processing' : 'failed', message };
  }
}
