import type { NextApiRequest, NextApiResponse } from 'next';
import type { SupabaseClient } from '@supabase/supabase-js';
import { build, check, fromData, ItData, RECEIPTS } from '@/lib/fatturapa';
import { IntermediaryError, INTERMEDIARIES, intermediaryList, ItCreds, ItProviderId } from '@/lib/sdiIntermediary';
import { handle, HttpError, isUuid, serverKey, userClient } from '@/lib/zatca/server';

// Italy: FatturaPA through an SDI intermediary (migrations 1070 and 1072, lib/fatturapa.ts, lib/sdiIntermediary.ts).
// Always as the signed-in person, so every role check in the database applies:
//   providers   the intermediaries Get-ly can talk to and which credentials each needs (never the values)
//   credential  save or remove one credential in Vault (managers)
//   send        build the FatturaPA XML, run the SDI checks, send it, record it
//   refresh     ask the intermediary for SDI's receipts and update the status
// Sandbox first: a company's environment decides which intermediary address is used.

export const config = { maxDuration: 60 };

async function rpc<T = any>(db: SupabaseClient, name: string, params: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.schema('einvoice').rpc(name, params);
  if (error) throw new HttpError(error.code === '42501' ? 403 : 400, error.message || 'That didn’t work');
  return data as T;
}

type Ctx = { provider: ItProviderId | null; environment: 'sandbox' | 'production'; secrets: Record<string, string | null>; is_demo: boolean };

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, action } = req.body || {};
  if (action === 'providers') { res.json({ providers: intermediaryList() }); return; }
  if (!isUuid(tenant)) throw new HttpError(400, 'Choose a company first');
  const db = userClient(req);

  if (action === 'credential') {
    const { environment, kind, value } = req.body || {};
    if (environment !== 'sandbox' && environment !== 'production') throw new HttpError(400, 'Choose sandbox or production');
    const v = value == null || value === '' ? null : String(value).trim();
    if (v && /\s/.test(v) && kind !== 'password') throw new HttpError(400, 'That has spaces in it. Paste it exactly as the intermediary shows it.');
    await rpc(db, 'itfr_srv_put_secret', { p_key: serverKey(), p_tenant: tenant, p_country: 'IT', p_env: environment, p_kind: String(kind || ''), p_value: v });
    res.json({ saved: v != null });
    return;
  }

  const ctx = await rpc<Ctx>(db, 'itfr_srv_context', { p_key: serverKey(), p_tenant: tenant, p_country: 'IT' });
  const adapter = ctx.provider ? INTERMEDIARIES[ctx.provider] : null;
  const creds: ItCreds = { environment: ctx.environment, secrets: ctx.secrets || {} };

  if (action === 'send') {
    const { kind, ref } = req.body || {};
    if (kind !== 'invoice' && kind !== 'credit_note') throw new HttpError(400, 'Choose an invoice or a credit note');
    if (!isUuid(ref)) throw new HttpError(400, 'Choose a document');
    if (!adapter) throw new HttpError(400, 'Choose your SDI intermediary in the Italy company details first');
    const data = await rpc<ItData & { sdi?: { status: string } | null }>(db, 'it_data', { p_tenant: tenant, p_kind: kind, p_ref: ref });
    if (data.sdi && ['sent', 'delivered', 'not_delivered', 'accepted'].includes(data.sdi.status)) throw new HttpError(409, 'This document is already with SDI');
    // Check first with a placeholder progressive, so a document with gaps does not use up a file number
    const pre = check(fromData(data, { progressive: '00000' }));
    if (!pre.ok) { res.status(400).json({ error: 'This document is missing details SDI needs', missing: pre.missing, warnings: pre.warnings }); return; }
    const progressive = await rpc<string>(db, 'it_next_progressive', { p_tenant: tenant });
    const doc = fromData(data, { progressive });
    const { xml, filename } = build(doc);
    const base = { kind, ref_id: ref, number: data.number, doc_type: doc.type, provider: adapter.id, environment: ctx.environment, progressive, filename, xml };
    if (ctx.is_demo) {
      const saved = await rpc(db, 'it_document_save', { p_tenant: tenant, p_data: { ...base, status: 'queued', error: 'Demo companies never send anything to SDI.' } });
      res.status(202).json({ document: saved, sent: false }); return;
    }
    if (!adapter.ready(creds)) {
      const saved = await rpc(db, 'it_document_save', { p_tenant: tenant, p_data: { ...base, status: 'queued',
        error: `Add your ${adapter.name} ${ctx.environment} login (Italy company details → Intermediary login). The file is ready and numbered.` } });
      res.status(202).json({ document: saved, sent: false, warnings: pre.warnings }); return;
    }
    try {
      const out = await adapter.send(xml, filename, creds);
      const saved = await rpc(db, 'it_document_save', { p_tenant: tenant, p_data: { ...base, status: out.status, provider_ref: out.provider_ref, sdi_id: out.sdi_id,
        response: out.response ?? null, error: out.status === 'rejected' ? out.message || 'Rejected' : null } });
      res.json({ document: saved, sent: true, warnings: pre.warnings });
    } catch (err: any) {
      const saved = await rpc(db, 'it_document_save', { p_tenant: tenant, p_data: { ...base, status: 'failed', error: err?.message,
        response: err instanceof IntermediaryError ? { error: err.detail } : null } });
      res.status(err instanceof IntermediaryError ? err.status : 502).json({ error: err?.message || 'Sending failed', document: saved });
    }
    return;
  }

  if (action === 'refresh') {
    const { document } = req.body || {};
    if (!isUuid(document)) throw new HttpError(400, 'Choose a sent document');
    const row = await rpc<any>(db, 'it_document_get', { p_tenant: tenant, p_id: document });
    if (!row) throw new HttpError(404, 'Not found');
    if (!row.provider_ref) throw new HttpError(400, 'This document has not reached the intermediary yet');
    const a = INTERMEDIARIES[row.provider as ItProviderId];
    if (!a) throw new HttpError(400, 'Unknown intermediary');
    const out = await a.status(row.provider_ref, { ...creds, environment: row.environment });
    const receipts = out.receipts.length ? out.receipts : row.receipts;
    const rejected = out.receipts.find((r) => r.type === 'NS');
    const saved = await rpc(db, 'it_document_save', { p_tenant: tenant, p_data: { id: row.id, status: out.status, sdi_id: out.sdi_id, receipts,
      response: out.response ?? null, error: rejected ? `${RECEIPTS.NS.label}: ${rejected.message || ''}`.slice(0, 2000) : null } });
    res.json({ document: saved });
    return;
  }

  throw new HttpError(400, 'Unknown action');
});
