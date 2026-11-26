import type { NextApiRequest, NextApiResponse } from 'next';
import { checkCades, signCades } from '@/lib/einvoiceDirect/cades';
import {
  buildDocument, EtaBuildError, EtaCanonical, EtaEnv, EtaSettings, getDocumentDetails, parseKeepNumbers, readErrors,
  sha256Hex, shareUrl, submitDocuments, token, toJsonText, withSignature
} from '@/lib/einvoiceDirect/eta';
import { assertPublic } from '@/lib/publicAddress';
import { handle, HttpError, isUuid, srv, userClient } from '@/lib/zatca/server';

// Egypt ETA e-invoicing, one action per call:
//   test     sign in to the ETA with the company's ERP client ID and secret
//   send     build the v1.0 document from an invoice, sign it, submit it, keep the ETA uuid and
//            long id; the QR on the printed invoice links to the ETA's public page
//   sign     finish a document that was waiting for a signature from the company's USB token
//   refresh  ask the ETA whether a submitted document is valid or invalid
//
// Signing. The ETA only accepts documents signed (CAdES-BES) with the taxpayer's e-seal
// certificate from an Egyptian CA, which normally lives on a USB token that can't leave the office.
// Three ways, chosen in the ETA settings:
//   server    a PEM private key + certificate kept in Vault (HSM-exported or soft certificate)
//   external  the company's own signing service next to the token: we POST
//             { serialized, sha256, internal_id, rin } with "Authorization: Bearer <signer token>"
//             and expect { signature: "<base64 CAdES-BES>" } back
//   manual    the document waits (awaiting_signature); someone signs the serialised text with the
//             ETA signing tool and pastes the signature on the screen
// In pre-production, version 0.9 documents skip signature checks (ETA SDK /documents/invoice-v0-9/).
// Demo companies never call the ETA.

export const config = { maxDuration: 60 };

type Ctx = { profile: { environment: EtaEnv; status: string; settings: EtaSettings }; secrets: Record<string, string | null>; is_demo: boolean; company: string };
type Row = { id: string; status: string; payload: any; to_sign: string | null; official_id: string | null; long_id: string | null; number: string };

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, action, invoice_id, submission_id, signature } = req.body || {};
  if (!isUuid(tenant)) throw new HttpError(400, 'Choose a company first');
  const db = userClient(req);
  const ctx = await srv<Ctx>(db, 'srv_direct_context', { p_tenant: tenant, p_scheme: 'eta' });
  const env = ctx.profile.environment;
  const s = ctx.profile.settings || ({} as EtaSettings);

  const setup = (data: Record<string, unknown>) => srv(db, 'srv_direct_setup', { p_tenant: tenant, p_scheme: 'eta', p_data: data });
  const result = (id: string, data: Record<string, unknown>) => srv(db, 'srv_direct_result', { p_tenant: tenant, p_id: id, p_data: data });

  const signIn = async () => {
    const { client_id, client_secret } = ctx.secrets;
    if (!client_id || !client_secret) throw new HttpError(400, 'Add the ETA client ID and client secret first (ETA portal → your ERP registration)');
    const t = await token(env, client_id, client_secret);
    if (!t.token) throw new HttpError(t.status === 0 ? 502 : 400, t.error || 'The ETA refused to sign in');
    return t.token;
  };

  if (action === 'test') {
    if (ctx.is_demo) {
      await setup({ status: 'active', check: { ok: true, step: 'test', message: 'Demo company: nothing was sent to the ETA.', at: new Date().toISOString() } });
      res.json({ ok: true, demo: true });
      return;
    }
    const { client_id, client_secret } = ctx.secrets;
    if (!client_id || !client_secret) throw new HttpError(400, 'Add the ETA client ID and client secret first');
    const t = await token(env, client_id, client_secret, true);
    const ok = !!t.token;
    const message = ok ? `Signed in to the ETA ${env === 'sandbox' ? 'pre-production' : 'production'} system.` : t.error!;
    await setup({ ...(ok ? { status: 'active' } : {}), check: { ok, step: 'test', message, at: new Date().toISOString(), detail: { http: t.status } } });
    if (!ok) throw new HttpError(400, message);
    res.json({ ok: true });
    return;
  }

  // Submits a signed document and records the answer
  const submit = async (row: { id: string }, docText: string) => {
    const t = await signIn();
    const r = await submitDocuments(env, t, [docText]);
    const accepted = r.body?.acceptedDocuments?.[0];
    if (r.status === 202 && accepted?.uuid) {
      const qr = accepted.longId ? shareUrl(env, accepted.uuid, accepted.longId) : null;
      await result(row.id, { status: 'submitted', official_id: accepted.uuid, long_id: accepted.longId || null, submission_id: r.body.submissionUUID || null, qr, response: r.body, errors: [] });
      // The ETA validates in the background; one quick look usually has the answer
      await new Promise((ok) => setTimeout(ok, 2500));
      const d = await getDocumentDetails(env, t, accepted.uuid);
      return settle(row.id, d, accepted.uuid, accepted.longId);
    }
    const errors = readErrors(r.body);
    const retry = r.status === 0 || r.status === 429 || r.status >= 500 || r.status === 422;
    if (!errors.length) errors.push({ code: r.network ? 'NETWORK' : `HTTP_${r.status}`, plain: r.network ? `The ETA couldn’t be reached: ${r.network}` : `The ETA answered HTTP ${r.status}` });
    const status = retry ? 'failed' : 'rejected';
    await result(row.id, { status, response: r.body ?? { network: r.network }, errors });
    return { id: row.id, status, errors };
  };

  const settle = async (id: string, d: Awaited<ReturnType<typeof getDocumentDetails>>, uuid: string, longId?: string | null) => {
    const st = String(d.body?.status || '').toLowerCase();
    if (!d.ok || !st || st === 'submitted') return { id, status: 'submitted', official_id: uuid };
    if (st === 'valid') {
      await result(id, { status: 'valid', long_id: d.body.longId || longId || null, qr: shareUrl(env, uuid, d.body.longId || longId), errors: [] });
      return { id, status: 'valid', official_id: uuid };
    }
    if (st === 'invalid') {
      const errors = readErrors(d.body);
      await result(id, { status: 'invalid', errors: errors.length ? errors : [{ code: 'INVALID', plain: 'The ETA marked this document invalid.' }] });
      return { id, status: 'invalid', errors };
    }
    if (st === 'cancelled' || st === 'rejected') {
      await result(id, { status: 'cancelled', errors: [{ code: st.toUpperCase(), plain: st === 'cancelled' ? 'This document was cancelled on the ETA portal.' : 'The receiver rejected this document on the ETA portal.' }] });
      return { id, status: 'cancelled' };
    }
    return { id, status: 'submitted', official_id: uuid };
  };

  if (action === 'send') {
    if (!isUuid(invoice_id)) throw new HttpError(400, 'Choose an invoice');
    if (!ctx.is_demo && ctx.profile.status !== 'active') throw new HttpError(400, 'Test the ETA sign-in first');
    const src = await srv<EtaCanonical>(db, 'srv_direct_source', { p_tenant: tenant, p_scheme: 'eta', p_invoice: invoice_id });
    let built;
    try { built = buildDocument(src, s, env); } catch (err: any) { throw new HttpError(400, err instanceof EtaBuildError ? err.message : 'This invoice can’t be turned into an ETA document'); }
    const row = await srv<Row>(db, 'srv_direct_claim', { p_tenant: tenant, p_scheme: 'eta', p_invoice: invoice_id, p_number: src.number, p_seq: false });
    const docText = toJsonText(built.doc as any);
    const payload = { json: docText, sha256: built.sha256, version: built.version };

    if (ctx.is_demo) {
      const fake = built.sha256.slice(0, 26).toUpperCase();
      await result(row.id, { status: 'demo', payload, to_sign: built.serialized, official_id: fake, long_id: built.sha256.slice(0, 42), qr: shareUrl(env, fake, built.sha256.slice(0, 42)), errors: [] });
      res.json({ id: row.id, status: 'demo' });
      return;
    }

    let sig: string | null = null;
    if (built.version === '0.9') sig = 'unsigned-v0.9';
    else if (s.signer === 'server') {
      if (!ctx.secrets.signing_key || !s.certificate) throw new HttpError(400, 'Add the signing certificate and private key in the ETA settings, or choose another way to sign');
      try { sig = signCades(Buffer.from(built.serialized, 'utf8'), s.certificate, ctx.secrets.signing_key); }
      catch (err: any) { await result(row.id, { status: 'failed', payload, to_sign: built.serialized, errors: [{ code: 'SIGNING', plain: `Signing failed: ${err?.message || err}` }] }); throw new HttpError(400, `Signing failed: ${err?.message || 'unknown problem'}`); }
    } else if (s.signer === 'external') {
      if (!s.signer_url || !/^https:\/\//.test(s.signer_url)) throw new HttpError(400, 'Add the https address of your signing service in the ETA settings');
      try {
        // Public https hosts only, and a redirect counts as a failure
        await assertPublic(new URL(s.signer_url));
        const r = await fetch(s.signer_url, {
          method: 'POST', redirect: 'manual',
          headers: { 'Content-Type': 'application/json', ...(ctx.secrets.signer_token ? { Authorization: `Bearer ${ctx.secrets.signer_token}` } : {}) },
          body: JSON.stringify({ serialized: built.serialized, sha256: built.sha256, internal_id: src.number, rin: s.rin }),
          signal: AbortSignal.timeout(20000)
        });
        if (r.status >= 300 && r.status < 400) throw new Error('the signing service redirected to another address');
        const body = await r.json().catch(() => null);
        if (!r.ok || typeof body?.signature !== 'string') throw new Error(body?.error || `the signing service answered HTTP ${r.status}`);
        sig = body.signature;
      } catch (err: any) {
        const plain = `Your signing service didn’t sign it: ${err?.message || err}. It is waiting; you can sign it by hand or try again.`;
        await result(row.id, { status: 'awaiting_signature', payload, to_sign: built.serialized, errors: [{ code: 'SIGNER', plain }] });
        res.status(502).json({ id: row.id, status: 'awaiting_signature', error: plain });
        return;
      }
    }
    if (!sig) {
      await result(row.id, { status: 'awaiting_signature', payload, to_sign: built.serialized, errors: [] });
      res.json({ id: row.id, status: 'awaiting_signature' });
      return;
    }
    if (built.version !== '0.9') {
      const chk = checkCades(sig, Buffer.from(built.serialized, 'utf8'));
      if (!chk.ok) {
        await result(row.id, { status: 'awaiting_signature', payload, to_sign: built.serialized, errors: [{ code: 'SIGNATURE', plain: chk.problem! }] });
        throw new HttpError(400, chk.problem!);
      }
    }
    await result(row.id, { payload, to_sign: built.serialized });
    res.json(await submit(row, withSignature(built.doc as any, sig)));
    return;
  }

  if (action === 'sign') {
    if (!isUuid(submission_id)) throw new HttpError(400, 'Choose the document');
    const row = await srv<Row>(db, 'srv_direct_get', { p_tenant: tenant, p_id: submission_id });
    if (row.status !== 'awaiting_signature' || !row.payload?.json || !row.to_sign) throw new HttpError(400, 'This document isn’t waiting for a signature');
    if (sha256Hex(row.to_sign) !== row.payload.sha256) throw new HttpError(400, 'The stored document changed. Send the invoice again.');
    const sig = String(signature || '').replace(/\s+/g, '');
    const chk = checkCades(sig, Buffer.from(row.to_sign, 'utf8'));
    if (!chk.ok) throw new HttpError(400, chk.problem!);
    const claimed = await srv<Row>(db, 'srv_direct_claim', { p_tenant: tenant, p_scheme: 'eta', p_invoice: (row as any).invoice_id, p_number: row.number, p_seq: false });
    const doc = parseKeepNumbers(row.payload.json) as Record<string, any>;
    res.json(await submit(claimed, withSignature(doc, sig)));
    return;
  }

  if (action === 'refresh') {
    if (!isUuid(submission_id)) throw new HttpError(400, 'Choose the document');
    const row = await srv<Row>(db, 'srv_direct_get', { p_tenant: tenant, p_id: submission_id });
    if (!row.official_id || row.status === 'demo') throw new HttpError(400, 'There is nothing at the ETA to check yet');
    const t = await signIn();
    const d = await getDocumentDetails(env, t, row.official_id);
    if (!d.ok && d.status !== 404) throw new HttpError(502, d.network ? `The ETA couldn’t be reached: ${d.network}` : `The ETA answered HTTP ${d.status}`);
    res.json(await settle(row.id, d, row.official_id, row.long_id));
    return;
  }

  throw new HttpError(400, 'Unknown ETA action');
});
