import type { NextApiRequest, NextApiResponse } from 'next';
import { createHash } from 'crypto';
import { buildFa3, Fa3Error, Source } from '@/lib/ksef/fa3';
import { KsefClient, KsefError, plainKsef } from '@/lib/ksef/client';
import { Claimed, KsefContext, processClaimed } from '@/lib/ksef/server';
import { createTestToken } from '@/lib/ksef/testIdentity';
import { handle, HttpError, isUuid, srv, userClient } from '@/lib/zatca/server';

// Poland KSeF, straight from the ERP (no provider in between). One route, several actions:
//   connect     {token}                       check a pasted KSeF token against KSeF, then keep it in Vault
//   test_token                                TEST environment only: make a test token for the company's NIP
//   check                                     sign in with the saved token to see that it still works
//   send        {source_type, source_id}      build FA(3), send it, wait briefly for the KSeF number
//   refresh     {document_id}                 retry a failed send, or check a document KSeF is still verifying
// The token goes from the browser to here once (connect) and never comes back.

export const config = { maxDuration: 60 };

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, action } = req.body || {};
  if (!isUuid(tenant)) throw new HttpError(400, 'Choose a company');
  const db = userClient(req);
  const ctx = await srv<KsefContext>(db, 'srv_ksef_context', { p_tenant: tenant });
  const env = ctx.settings.environment;

  if (action === 'connect' || action === 'test_token') {
    let token: string;
    let kind: 'pasted' | 'test';
    if (action === 'test_token') {
      if (env !== 'test') throw new HttpError(400, 'Test tokens are only for the KSeF test environment. For demo or production, create a token in the KSeF taxpayer app and paste it here.');
      try {
        ({ token } = await createTestToken(ctx.settings.nip, ctx.settings.seller_name));
      } catch (e: any) {
        throw new HttpError(502, `KSeF couldn’t make a test token: ${e instanceof KsefError ? plainKsef(e) : e?.message || 'unknown problem'}`);
      }
      kind = 'test';
    } else {
      token = String(req.body?.token || '').trim();
      if (token.length < 20 || token.length > 400 || /\s/.test(token)) throw new HttpError(400, 'That doesn’t look like a KSeF token. Copy the whole token from the KSeF taxpayer app.');
      kind = 'pasted';
    }
    if (ctx.is_demo && env !== 'test') throw new HttpError(400, 'Demo companies can only use the KSeF test environment');
    try {
      await new KsefClient(env).authenticateWithToken(ctx.settings.nip, token);
    } catch (e: any) {
      throw new HttpError(400, `KSeF didn’t accept this token for NIP ${ctx.settings.nip}: ${e instanceof KsefError ? plainKsef(e) : e?.message || 'unknown problem'}`);
    }
    await srv(db, 'srv_ksef_set_token', { p_tenant: tenant, p_env: env, p_token: token, p_kind: kind });
    res.json({ ok: true, environment: env });
    return;
  }

  if (action === 'check') {
    if (!ctx.token) throw new HttpError(400, 'KSeF isn’t connected for this environment yet');
    try {
      await new KsefClient(env).authenticateWithToken(ctx.settings.nip, ctx.token);
      await srv(db, 'srv_ksef_checked', { p_tenant: tenant, p_error: null });
      res.json({ ok: true });
    } catch (e: any) {
      const message = e instanceof KsefError ? plainKsef(e) : 'KSeF sign-in failed';
      await srv(db, 'srv_ksef_checked', { p_tenant: tenant, p_error: message });
      res.json({ ok: false, message });
    }
    return;
  }

  if (action === 'send') {
    const { source_type, source_id } = req.body || {};
    if (!['invoice', 'credit_note'].includes(source_type) || !isUuid(source_id)) throw new HttpError(400, 'Choose an invoice or credit note');
    if (!ctx.token) throw new HttpError(400, 'Connect KSeF first (paste a KSeF token, or make a test token on the test environment)');
    const src = await srv<Source & { existing: { id: string; status: string; ksef_number: string | null } | null }>(db, 'srv_ksef_source', { p_tenant: tenant, p_type: source_type, p_id: source_id });
    if (src.existing) {
      if (src.existing.status === 'accepted') throw new HttpError(409, `This is already in KSeF (KSeF number ${src.existing.ksef_number}).`);
      throw new HttpError(409, 'This one is already with KSeF. Use Retry or Check status in the list.');
    }
    if (source_type === 'credit_note' && !src.original_ksef_number) {
      // Allowed (the original was invoiced outside KSeF, marked NrKSeFN), but say so
      res.setHeader('X-Ksef-Note', 'original-outside-ksef');
    }
    let built;
    try {
      built = buildFa3({ ...ctx.settings, name: ctx.settings.seller_name }, src);
    } catch (e: any) {
      throw new HttpError(400, e instanceof Fa3Error ? e.message : 'This document can’t be turned into a KSeF invoice');
    }
    const reserved = await srv<{ id: string }>(db, 'srv_ksef_reserve', { p_tenant: tenant, p_data: {
      source_type, source_id, kind: built.kind, number: built.number, customer_name: built.buyerName || null, issue_date: built.issueDate,
      currency: built.currency, total_net: built.totalNet, total_vat: built.totalVat, total: built.total, xml: built.xml,
      invoice_hash: createHash('sha256').update(built.xml, 'utf8').digest('base64') } });
    const claimed = await srv<Claimed | null>(db, 'srv_ksef_claim', { p_tenant: tenant, p_doc: reserved.id });
    if (!claimed) { res.json({ id: reserved.id, status: 'queued', message: 'Queued. It goes to KSeF within a few minutes.' }); return; }
    res.json({ id: reserved.id, ...(await processClaimed(db, tenant, ctx, claimed)) });
    return;
  }

  if (action === 'refresh') {
    const { document_id } = req.body || {};
    if (!isUuid(document_id)) throw new HttpError(400, 'Choose a document');
    let claimed = await srv<Claimed | null>(db, 'srv_ksef_claim', { p_tenant: tenant, p_doc: document_id });
    if (!claimed) {
      // Accepted with the UPO still missing
      const upo = await srv<{ id: string; environment: any; session_ref: string; ksef_number: string } | null>(db, 'srv_ksef_claim_upo', { p_tenant: tenant, p_doc: document_id });
      if (upo) claimed = { ...upo, status: 'accepted', xml: '', number: '', invoice_ref: 'x', attempts: 0, has_upo: false };
    }
    if (!claimed) throw new HttpError(409, 'Nothing to do for this one right now: it is already being sent, or KSeF has finished with it.');
    res.json({ id: document_id, ...(await processClaimed(db, tenant, ctx, claimed)) });
    return;
  }

  throw new HttpError(400, 'Unknown action');
});
