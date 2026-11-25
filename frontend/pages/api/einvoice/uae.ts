import type { NextApiRequest, NextApiResponse } from 'next';
import type { SupabaseClient } from '@supabase/supabase-js';
import { AeData, build, check, fromData } from '@/lib/pintae';
import { AspContext, AspError, ASPS, aspList, AspId } from '@/lib/uaeAsp';
import { handle, HttpError, isUuid, userClient } from '@/lib/zatca/server';

// UAE e-invoicing through an accredited service provider (migration 1031, lib/pintae.ts, lib/uaeAsp.ts).
// One action per call, always as the signed-in person so every role check in the database applies:
//   providers  which providers this server has keys for (never the keys)
//   send       build the PINT AE XML for an invoice or credit note, check it, send it to the company's provider, log it
//   refresh    ask the provider for the latest status of a sent document
//   inbound    fetch supplier e-invoices received through the provider
// Nothing leaves the server until Get-ly has a provider contract and its keys are set (see lib/uaeAsp.ts).

export const config = { maxDuration: 60 };

async function rpc<T = any>(db: SupabaseClient, name: string, params: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.schema('einvoice').rpc(name, params);
  if (error) throw new HttpError(error.code === '42501' ? 403 : 400, error.message || 'That didn’t work');
  return data as T;
}

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, action } = req.body || {};
  if (action === 'providers') { res.json({ providers: aspList() }); return; }
  if (!isUuid(tenant)) throw new HttpError(400, 'Choose a company first');
  const db = userClient(req);
  const overview = await rpc<any>(db, 'uae_overview', { p_tenant: tenant });
  const profile = overview?.profile;
  const aspId = profile?.asp as AspId | null;
  const adapter = aspId ? ASPS[aspId] : null;
  const ctx: AspContext = { participant: profile?.asp_participant || null, environment: profile?.asp_environment === 'production' ? 'production' : 'sandbox' };

  if (action === 'send') {
    const { kind, ref } = req.body || {};
    if (kind !== 'invoice' && kind !== 'credit_note') throw new HttpError(400, 'Choose an invoice or a credit note');
    if (!isUuid(ref)) throw new HttpError(400, 'Choose a document');
    const data = await rpc<AeData>(db, 'uae_data', { p_tenant: tenant, p_kind: kind, p_ref: ref });
    const doc = fromData(data);
    const c = check(doc);
    if (!c.ok) {
      res.status(400).json({ error: 'This document is missing details the UAE format needs', missing: c.missing, warnings: c.warnings });
      return;
    }
    const { xml } = build(doc);
    if (!adapter) throw new HttpError(400, 'Choose your e-invoicing service provider in the UAE setup first');
    const base = { kind, ref_id: ref, number: data.number, asp: adapter.id, environment: ctx.environment, xml };
    if (!adapter.configured()) {
      const saved = await rpc(db, 'uae_submission_save', { p_tenant: tenant, p_data: { ...base, status: 'queued',
        error: `${adapter.name} is not connected yet: Get-ly needs its contract and keys. The document is ready and will be sent once connected.` } });
      res.status(202).json({ submission: saved, sent: false, warnings: c.warnings });
      return;
    }
    try {
      const out = await adapter.send(xml, ctx, String(ref));
      const saved = await rpc(db, 'uae_submission_save', { p_tenant: tenant, p_data: { ...base, status: out.status, provider_ref: out.provider_ref,
        response: out.response ?? null, error: out.status === 'rejected' ? `Rejected by ${adapter.name}` : null } });
      res.json({ submission: saved, sent: true, warnings: c.warnings });
    } catch (err: any) {
      const saved = await rpc(db, 'uae_submission_save', { p_tenant: tenant, p_data: { ...base, status: 'failed', error: err?.message,
        response: err instanceof AspError ? { error: err.detail } : null } });
      res.status(err instanceof AspError ? err.status : 502).json({ error: err?.message || 'Sending failed', submission: saved });
    }
    return;
  }

  if (action === 'refresh') {
    const { submission } = req.body || {};
    if (!isUuid(submission)) throw new HttpError(400, 'Choose a sent document');
    const sub = await rpc<any>(db, 'uae_submission_get', { p_tenant: tenant, p_id: submission });
    if (!sub) throw new HttpError(404, 'Not found');
    if (!sub.provider_ref) throw new HttpError(400, 'This document has not reached the service provider yet');
    const a = ASPS[sub.asp as AspId];
    if (!a) throw new HttpError(400, 'Unknown service provider');
    const out = await a.status(sub.provider_ref, { ...ctx, environment: sub.environment });
    const saved = await rpc(db, 'uae_submission_save', { p_tenant: tenant, p_data: { id: sub.id, status: out.status, response: out.response ?? null,
      error: out.status === 'rejected' ? out.message || `Rejected by ${a.name}` : null } });
    res.json({ submission: saved });
    return;
  }

  if (action === 'inbound') {
    if (!adapter) throw new HttpError(400, 'Choose your e-invoicing service provider in the UAE setup first');
    if (!adapter.configured()) throw new HttpError(503, `${adapter.name} is not connected yet: Get-ly needs its contract and keys.`);
    const docs = await adapter.inbound(profile?.inbound_since || null, ctx);
    const r = await rpc<{ added: number }>(db, 'uae_inbound_add', { p_tenant: tenant, p_docs: docs.map((d) => ({ ...d, asp: adapter.id })) });
    res.json({ received: docs.length, added: r.added });
    return;
  }

  throw new HttpError(400, 'Unknown action');
});
