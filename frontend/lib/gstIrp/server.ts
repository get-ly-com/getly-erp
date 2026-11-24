import type { SupabaseClient } from '@supabase/supabase-js';
import { HttpError, serverKey } from '@/lib/zatca/server';
import { Answer, authenticate, cancelIrn, Credentials, Env, ewbByIrn, generateIrn, Irp, irnByDoc, IrnResult, irpTime, retryable, Session, sessionExpired } from './api';
import { BuildError, buildInv01, ewbDetails, irpDate, Source } from './build';
import { toSource, tooOld } from './map';
export { toSource, tooOld };

// Sends one claimed document to the IRP and records the answer; cancels an IRN; makes an e-way bill
// from an IRN. Every database call goes through the einvoice.gst_srv_* functions, which need the server
// key; credentials and the IRP session come back only to this server code. Server only.

export async function gstSrv<T = any>(db: SupabaseClient, name: string, params: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.schema('einvoice').rpc(name, { p_key: serverKey(), ...params });
  if (error) {
    const status = error.code === '42501' ? 403 : error.code === 'P0001' ? 400 : error.code === 'PGRST301' ? 401 : 500;
    throw new HttpError(status, status === 500 ? 'Something went wrong talking to the database. Please try again.' : error.message);
  }
  return data as T;
}

export type GstSettings = {
  tenant_id: string; environment: Env; irp: Irp; enabled: boolean; auto: boolean; report_within_30: boolean;
  gstin: string | null; legal_name: string | null; trade_name: string | null; address1: string | null; address2: string | null;
  location: string | null; pincode: string | null; state_code: string | null; phone: string | null; email: string | null;
  default_hsn: string | null; default_unit: string | null; default_is_service: boolean; production_url: string | null;
};
export type GstContext = {
  settings: GstSettings; is_demo: boolean; public_key: string | null;
  api_user: string | null; api_password: string | null; client_id: string | null; client_secret: string | null;
  session: Session | null;
};
export type Doc = {
  id: string; environment: Env; source_type: 'invoice' | 'credit_note'; source_id: string; doc_type: 'INV' | 'CRN' | 'DBN';
  number: string; doc_date: string; status: string; options: Record<string, any>; irn: string | null; ack_date: string | null;
  can_cancel: boolean; ewb_no: string | null;
};
export type Problem = { code: string; plain: string; message?: string };
export type SendResult = { id: string; status: string; irn: string | null; ack_no: string | null; errors: Problem[] };

export function credentials(ctx: GstContext): Credentials | Problem {
  const env = ctx.settings.environment;
  const missing = [
    !ctx.settings.gstin && 'your GSTIN',
    !ctx.api_user && 'the API user name', !ctx.api_password && 'the API password',
    !ctx.client_id && 'the client id', !ctx.client_secret && 'the client secret',
    !ctx.public_key && `the IRP ${env} public key`,
    env === 'production' && !ctx.settings.production_url && 'the production API URL (given by the IRP after IP whitelisting)'
  ].filter(Boolean);
  if (missing.length) return { code: 'NO_CREDENTIALS', plain: `Add ${missing.join(', ')} for the IRP ${env} on the GST e-invoice page. Waiting documents go out once they are saved.` };
  return { client_id: ctx.client_id!, client_secret: ctx.client_secret!, api_user: ctx.api_user!, api_password: ctx.api_password!, gstin: ctx.settings.gstin!, public_key: ctx.public_key!, production_url: ctx.settings.production_url };
}

// A live session, signing in again when there is none or it is about to run out
export async function session(db: SupabaseClient, tenant: string, ctx: GstContext, creds: Credentials, force = false): Promise<Session | Answer> {
  const s = ctx.session;
  if (!force && s?.token && s?.sek && Date.parse(s.expires_at) > Date.now() + 10 * 60_000) return s;
  const a = await authenticate(ctx.settings.environment, ctx.settings.irp, creds);
  if (!a.ok || !a.data) return a;
  ctx.session = a.data;
  await gstSrv(db, 'gst_srv_put_session', { p_tenant: tenant, p_env: ctx.settings.environment, p_session: a.data });
  return a.data;
}

// Calls the IRP with a session, signing in again once if the session was refused
async function withSession<T>(db: SupabaseClient, tenant: string, ctx: GstContext, creds: Credentials, fn: (s: Session) => Promise<Answer<T>>): Promise<Answer<T>> {
  let s = await session(db, tenant, ctx, creds);
  if (!('token' in s)) return s as Answer<T>;
  let a = await fn(s);
  if (!a.ok && sessionExpired(a)) {
    s = await session(db, tenant, ctx, creds, true);
    if (!('token' in s)) return s as Answer<T>;
    a = await fn(s);
  }
  return a;
}

function readIrn(d: IrnResult) {
  return {
    irn: d.Irn, ack_no: String(d.AckNo ?? ''), ack_date: irpTime(d.AckDt), signed_invoice: d.SignedInvoice || null, signed_qr: d.SignedQRCode || null,
    ewb_no: d.EwbNo ? String(d.EwbNo) : null, ewb_date: d.EwbDt ? irpTime(d.EwbDt) : null, ewb_valid_till: d.EwbValidTill ? irpTime(d.EwbValidTill) : null
  };
}

export async function sendClaimed(db: SupabaseClient, tenant: string, ctx: GstContext, doc: Doc): Promise<SendResult> {
  const record = async (data: Record<string, unknown>) => {
    const row = await gstSrv(db, 'gst_srv_result', { p_tenant: tenant, p_doc: doc.id, p_data: data });
    return { id: doc.id, status: row.status, irn: row.irn, ack_no: row.ack_no, errors: row.errors || [] } as SendResult;
  };
  if (ctx.is_demo) return record({ status: 'rejected', errors: [{ code: 'DEMO', plain: 'Demo companies never send anything to the IRP.' }] });
  if (doc.environment !== ctx.settings.environment) {
    return record({ status: 'rejected', errors: [{ code: 'ENVIRONMENT', plain: `This was queued for the IRP ${doc.environment}, but the company now uses ${ctx.settings.environment}. Send it again.` }] });
  }
  if (ctx.settings.report_within_30 && tooOld(doc.doc_date)) {
    return record({ status: 'rejected', errors: [{ code: '30_DAYS', plain: 'This document is more than 30 days old. Businesses with turnover of INR 10 crore or more can’t report documents to the IRP after 30 days, so the IRP will refuse it.' }] });
  }
  const creds = credentials(ctx);
  if ('code' in creds) return record({ status: 'failed', errors: [creds] });

  const src = await gstSrv(db, 'gst_srv_source', { p_tenant: tenant, p_doc: doc.id });
  let payload: Record<string, unknown>;
  try {
    const { settings, source } = toSource(ctx, src);
    payload = buildInv01(settings, source, { strict: ctx.settings.environment === 'production' });
  } catch (err: any) {
    if (err instanceof BuildError) return record({ status: 'rejected', errors: err.problems.map((p) => ({ code: 'SETUP', plain: p })) });
    throw err;
  }
  const env = ctx.settings.environment, irp = ctx.settings.irp;
  const a = await withSession(db, tenant, ctx, creds, (s) => generateIrn(env, irp, creds, s, payload));
  if (a.ok && a.data?.Irn) {
    return record({ status: 'registered', payload, http_status: a.httpStatus, ...readIrn(a.data), response: { Status: 1, AckNo: a.data.AckNo, Remarks: a.data.Remarks ?? null } });
  }
  // The IRP already has an IRN for this document (an earlier try got through but its answer was lost)
  if (a.errors.some((e) => e.code === '2150')) {
    const docNo = String((payload.DocDtls as any).No), docDt = String((payload.DocDtls as any).Dt);
    const again = await withSession(db, tenant, ctx, creds, (s) => irnByDoc(env, irp, creds, s, doc.doc_type, docNo, docDt));
    if (again.ok && again.data?.Irn) {
      return record({ status: 'registered', payload, http_status: again.httpStatus, ...readIrn(again.data),
        errors: [], response: { Status: 1, note: 'The IRP already had this document; details fetched by document number.' } });
    }
  }
  const status = retryable(a) ? 'failed' : 'rejected';
  return record({ status, payload, http_status: a.httpStatus || null, errors: a.errors, response: a.raw ?? (a.network ? { text: a.network } : null) });
}

export const CANCEL_REASONS: { id: '1' | '2' | '3' | '4'; label: string }[] = [
  { id: '1', label: 'Duplicate' }, { id: '2', label: 'Data entry mistake' }, { id: '3', label: 'Order cancelled' }, { id: '4', label: 'Other' }
];

export async function cancel(db: SupabaseClient, tenant: string, ctx: GstContext, doc: Doc, reason: '1' | '2' | '3' | '4', remark: string) {
  if (doc.status !== 'registered' || !doc.irn) throw new HttpError(400, 'Only a document with an IRN can be cancelled');
  if (doc.ewb_no) throw new HttpError(400, 'An e-way bill was made from this IRN. Cancel the e-way bill on the e-way bill portal first.');
  if (!doc.can_cancel) throw new HttpError(400, 'An IRN can only be cancelled within 24 hours of being generated. Issue a credit note instead.');
  const creds = credentials(ctx);
  if ('code' in creds) throw new HttpError(400, creds.plain);
  const a = await withSession(db, tenant, ctx, creds, (s) => cancelIrn(ctx.settings.environment, ctx.settings.irp, creds, s, doc.irn!, reason, remark));
  return gstSrv(db, 'gst_srv_cancelled', { p_tenant: tenant, p_doc: doc.id, p_data: a.ok
    ? { ok: true, reason, remark, cancelled_at: a.data?.CancelDate ? irpTime(a.data.CancelDate) : null }
    : { ok: false, errors: a.errors } });
}

export type EwbInput = NonNullable<Source['ewb']>;

export async function makeEwb(db: SupabaseClient, tenant: string, ctx: GstContext, doc: Doc, input: EwbInput) {
  if (doc.status !== 'registered' || !doc.irn) throw new HttpError(400, 'Get the IRN first. An e-way bill is made from the IRN.');
  if (doc.ewb_no) throw new HttpError(400, `This already has e-way bill ${doc.ewb_no}`);
  if (!input.vehicle_no && !input.doc_no && !input.transporter_gstin) throw new HttpError(400, 'Give the vehicle number, or the transporter’s GSTIN, or the transport document number.');
  const creds = credentials(ctx);
  if ('code' in creds) throw new HttpError(400, creds.plain);
  const body = { Irn: doc.irn, ...ewbDetails(input) };
  const a = await withSession(db, tenant, ctx, creds, (s) => ewbByIrn(ctx.settings.environment, ctx.settings.irp, creds, s, body));
  return gstSrv(db, 'gst_srv_ewb', { p_tenant: tenant, p_doc: doc.id, p_data: a.ok && a.data?.EwbNo
    ? { ok: true, ewb_no: String(a.data.EwbNo), ewb_date: irpTime(a.data.EwbDt), ewb_valid_till: a.data.EwbValidTill ? irpTime(a.data.EwbValidTill) : null, details: body }
    : { ok: false, details: body, errors: a.errors } });
}

// Checks the saved credentials by signing in
export async function check(db: SupabaseClient, tenant: string, ctx: GstContext) {
  const creds = credentials(ctx);
  if ('code' in creds) return { ok: false, errors: [creds] };
  const s = await session(db, tenant, ctx, creds, true);
  const ok = 'token' in s;
  const result = ok ? { ok: true, environment: ctx.settings.environment, expires_at: (s as Session).expires_at }
    : { ok: false, environment: ctx.settings.environment, errors: (s as Answer).errors };
  await gstSrv(db, 'gst_srv_check', { p_tenant: tenant, p_result: result });
  return result;
}

export { irpDate };
