import type { NextApiRequest, NextApiResponse } from 'next';
import type { SupabaseClient } from '@supabase/supabase-js';
import { build, check, fromData, type FrData, type FrFormat } from '@/lib/frenchEinvoice';
import { PlatformError, PLATFORMS, platformList, type FrCreds, type FrProviderId } from '@/lib/pdpPlatform';
import { handle, HttpError, isUuid, serverKey, userClient } from '@/lib/zatca/server';

// France: Factur-X / CII or UBL through a registered platform (migrations 1071 and 1072, lib/frenchEinvoice.ts,
// lib/pdpPlatform.ts). Always as the signed-in person, so every role check in the database applies:
//   providers   the platforms Get-ly can talk to and which credentials each needs (never the values)
//   credential  save or remove one credential in Vault (managers)
//   send        build the XML, run the French checks, send it, record the flow
//   refresh     ask the platform for the lifecycle statuses and update the flow
// Sandbox first: a company's environment decides which platform address is used.

export const config = { maxDuration: 60 };

async function rpc<T = any>(db: SupabaseClient, name: string, params: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.schema('einvoice').rpc(name, params);
  if (error) throw new HttpError(error.code === '42501' ? 403 : 400, error.message || 'That didn’t work');
  return data as T;
}

type Ctx = { provider: FrProviderId | null; environment: 'sandbox' | 'production'; secrets: Record<string, string | null>; is_demo: boolean };
const DONE = ['submitted', 'issued', 'received', 'made_available', 'in_hand', 'approved', 'partly_approved', 'completed', 'payment_sent', 'paid'];

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, action } = req.body || {};
  if (action === 'providers') { res.json({ providers: platformList() }); return; }
  if (!isUuid(tenant)) throw new HttpError(400, 'Choose a company first');
  const db = userClient(req);

  if (action === 'credential') {
    const { environment, kind, value } = req.body || {};
    if (environment !== 'sandbox' && environment !== 'production') throw new HttpError(400, 'Choose sandbox or production');
    const v = value == null || value === '' ? null : String(value).trim();
    if (v && /\s/.test(v)) throw new HttpError(400, 'That has spaces in it. Paste it exactly as the platform shows it.');
    await rpc(db, 'itfr_srv_put_secret', { p_key: serverKey(), p_tenant: tenant, p_country: 'FR', p_env: environment, p_kind: String(kind || ''), p_value: v });
    res.json({ saved: v != null });
    return;
  }

  const ctx = await rpc<Ctx>(db, 'itfr_srv_context', { p_key: serverKey(), p_tenant: tenant, p_country: 'FR' });
  const adapter = ctx.provider ? PLATFORMS[ctx.provider] : null;
  const creds: FrCreds = { environment: ctx.environment, secrets: ctx.secrets || {} };

  if (action === 'send') {
    const { kind, ref } = req.body || {};
    if (kind !== 'invoice' && kind !== 'credit_note') throw new HttpError(400, 'Choose an invoice or a credit note');
    if (!isUuid(ref)) throw new HttpError(400, 'Choose a document');
    if (!adapter) throw new HttpError(400, 'Choose your platform in the France company details first');
    const data = await rpc<FrData>(db, 'fr_data', { p_tenant: tenant, p_kind: kind, p_ref: ref });
    if (data.flow && DONE.includes(data.flow.status)) throw new HttpError(409, 'This document is already with your platform');
    const format: FrFormat = data.fr?.format === 'ubl' ? 'ubl' : 'cii';
    const doc = fromData(data);
    const pre = check(doc, format);
    if (pre.reporting && doc.buyer.consumer) throw new HttpError(400, 'Sales to private customers are reported (e-reporting), not sent as e-invoices');
    if (!pre.ok) { res.status(400).json({ error: 'This document is missing details the French rules need', missing: pre.missing, warnings: pre.warnings }); return; }
    const { xml, filename } = build(doc, format);
    const base = { kind, ref_id: ref, number: data.number, pdp: adapter.id, environment: ctx.environment, format, xml };
    if (ctx.is_demo) {
      const saved = await rpc(db, 'fr_flow_save', { p_tenant: tenant, p_data: { ...base, status: 'queued', error: 'Demo companies never send anything to a platform.' } });
      res.status(202).json({ flow: saved, sent: false }); return;
    }
    if (!adapter.ready(creds)) {
      const saved = await rpc(db, 'fr_flow_save', { p_tenant: tenant, p_data: { ...base, status: 'queued',
        error: `Add your ${adapter.name} ${ctx.environment} login (France company details → Platform login). The file is ready.` } });
      res.status(202).json({ flow: saved, sent: false, warnings: pre.warnings }); return;
    }
    try {
      const out = await adapter.send(xml, filename, format, creds);
      const saved = await rpc(db, 'fr_flow_save', { p_tenant: tenant, p_data: { ...base, status: out.status, status_code: out.status_code,
        provider_ref: out.provider_ref, response: out.response ?? null, error: out.status === 'rejected' ? 'Rejected by the platform' : null } });
      res.json({ flow: saved, sent: true, warnings: pre.warnings });
    } catch (err: any) {
      const saved = await rpc(db, 'fr_flow_save', { p_tenant: tenant, p_data: { ...base, status: 'failed', error: err?.message,
        response: err instanceof PlatformError ? { error: err.detail } : null } });
      res.status(err instanceof PlatformError ? err.status : 502).json({ error: err?.message || 'Sending failed', flow: saved });
    }
    return;
  }

  if (action === 'refresh') {
    const { flow } = req.body || {};
    if (!isUuid(flow)) throw new HttpError(400, 'Choose a sent document');
    const row = await rpc<any>(db, 'fr_flow_get', { p_tenant: tenant, p_id: flow });
    if (!row) throw new HttpError(404, 'Not found');
    if (!row.provider_ref) throw new HttpError(400, 'This document has not reached the platform yet');
    const a = PLATFORMS[row.pdp as FrProviderId];
    if (!a) throw new HttpError(400, 'Unknown platform');
    const out = await a.status(row.provider_ref, { ...creds, environment: row.environment });
    const lifecycle = out.lifecycle.length ? out.lifecycle : row.lifecycle;
    const bad = out.lifecycle.find((e) => e.status === 'rejected' || e.status === 'refused');
    const saved = await rpc(db, 'fr_flow_save', { p_tenant: tenant, p_data: { id: row.id, status: out.status, status_code: out.status_code, lifecycle,
      response: out.response ?? null, error: bad ? (bad.message || bad.status).slice(0, 2000) : null } });
    res.json({ flow: saved });
    return;
  }

  throw new HttpError(400, 'Unknown action');
});
