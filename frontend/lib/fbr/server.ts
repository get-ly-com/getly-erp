import type { SupabaseClient } from '@supabase/supabase-js';
import { HttpError, serverKey } from '@/lib/zatca/server';
import { BuildError, buildDiInvoice, callDi, diRetryable, DiSettings, DiSource, Env } from './di';
import { buildPosInvoice, callPos, PosSource, posRetryable } from './pos';

// Sends one claimed FBR document (an invoice for Digital Invoicing, or a till sale for POS) and
// records FBR's answer. Every database call goes through the einvoice.fbr_srv_* functions, which
// need the server key; the tokens come back only to this server code. Server only.

export async function fbrSrv<T = any>(db: SupabaseClient, name: string, params: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.schema('einvoice').rpc(name, { p_key: serverKey(), ...params });
  if (error) {
    const status = error.code === '42501' ? 403 : error.code === 'P0001' ? 400 : error.code === 'PGRST301' ? 401 : 500;
    throw new HttpError(status, status === 500 ? 'Something went wrong talking to the database. Please try again.' : error.message);
  }
  return data as T;
}

export type FbrContext = {
  settings: DiSettings & { tenant_id: string; di_enabled: boolean; pos_enabled: boolean; pos_id: string | null; pos_fee: boolean };
  is_demo: boolean; di_token: string | null; pos_token: string | null;
};

export type Claimed = { id: string; kind: 'di' | 'pos'; environment: Env; source_id: string; status: string; attempts: number };

export type SendResult = { id: string; status: string; fbr_number: string | null; errors: { code: string; plain: string; message?: string }[] };

export async function sendClaimed(db: SupabaseClient, tenant: string, ctx: FbrContext, doc: Claimed, opts: { validateOnly?: boolean; scenario?: string | null } = {}): Promise<SendResult> {
  const record = async (data: Record<string, unknown>) => {
    const row = await fbrSrv(db, 'fbr_srv_result', { p_tenant: tenant, p_doc: doc.id, p_data: data });
    return { id: doc.id, status: row.status, fbr_number: row.fbr_number, errors: row.errors || [] } as SendResult;
  };
  if (ctx.is_demo) return record({ status: 'rejected', errors: [{ code: 'DEMO', plain: 'Demo companies never send anything to FBR.' }] });
  if (doc.environment !== ctx.settings.environment) {
    return record({ status: 'rejected', errors: [{ code: 'ENVIRONMENT', plain: `This was made for FBR ${doc.environment}, but the company now uses ${ctx.settings.environment}. Send it again.` }] });
  }
  const source = await fbrSrv(db, 'fbr_srv_source', { p_tenant: tenant, p_kind: doc.kind, p_source: doc.source_id });

  if (doc.kind === 'di') {
    if (!ctx.di_token) return record({ status: 'failed', errors: [{ code: 'NO_TOKEN', plain: `Add your FBR Digital Invoicing ${doc.environment} security token on the FBR page. It goes out once the token is saved.` }] });
    let payload;
    try {
      payload = buildDiInvoice(ctx.settings, source as DiSource, { scenario: opts.scenario, sandbox: doc.environment === 'sandbox' });
    } catch (err: any) {
      if (err instanceof BuildError) return record({ status: 'rejected', errors: err.problems.map((p) => ({ code: 'SETUP', plain: p })) });
      throw err;
    }
    const answer = await callDi(doc.environment, opts.validateOnly ? 'validate' : 'post', ctx.di_token, payload);
    const status = answer.ok ? (opts.validateOnly ? 'valid' : 'accepted') : diRetryable(answer) ? 'failed' : 'rejected';
    return record({ status, payload, http_status: answer.httpStatus || null, fbr_number: answer.invoiceNumber, fbr_date: answer.dated,
      errors: answer.errors, response: answer.body && typeof answer.body === 'object' ? answer.body : { text: String(answer.body || answer.network || '') } });
  }

  if (!ctx.settings.pos_id || !ctx.pos_token) {
    return record({ status: 'failed', errors: [{ code: 'NO_TOKEN', plain: 'Add your FBR POS ID and POS token on the FBR page. Waiting sales go out once they are saved.' }] });
  }
  const payload = buildPosInvoice(ctx.settings.pos_id, source as PosSource, { fee: ctx.settings.pos_fee });
  const answer = await callPos(doc.environment, ctx.pos_token, payload);
  const status = answer.ok ? 'accepted' : posRetryable(answer) ? 'failed' : 'rejected';
  return record({ status, payload, http_status: answer.httpStatus || null, fbr_number: answer.invoiceNumber, errors: answer.errors,
    response: answer.body && typeof answer.body === 'object' ? answer.body : { text: String(answer.body || answer.network || '') } });
}
