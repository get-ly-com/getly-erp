import type { SupabaseClient } from '@supabase/supabase-js';
import { HttpError, serverKey } from '@/lib/zatca/server';
import { Answer, Env, getDocumentDetails, getSubmission, login, LoginError, Problem, problems, retryable, submitDocuments, validationLink } from './api';
import { BuildError, buildDocument, MySettings, MySource, packDocument, Signer } from './build';

// Sends one claimed MyInvois document and records LHDN's answer. Every database call goes through
// the einvoice.my_srv_* functions, which need the server key; the client secret, certificate and
// private key come back only to this server code. Server only.

export async function mySrv<T = any>(db: SupabaseClient, name: string, params: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.schema('einvoice').rpc(name, { p_key: serverKey(), ...params });
  if (error) {
    const status = error.code === '42501' ? 403 : error.code === 'P0001' ? 400 : error.code === 'PGRST301' ? 401 : 500;
    throw new HttpError(status, status === 500 ? 'Something went wrong talking to the database. Please try again.' : error.message);
  }
  return data as T;
}

export type MyContext = {
  settings: MySettings & { tenant_id: string; enabled: boolean; environment: Env; intermediary_tin: string | null };
  is_demo: boolean; client_id: string | null; client_secret: string | null; cert: string | null; key: string | null;
};

export type Claimed = { id: string; environment: Env; source_type: string; doc_type: string; status: string; attempts: number; submission_uid: string | null; uuid: string | null };

export type Outcome = { id: string; status: string; uuid: string | null; long_id: string | null; validation_link: string | null; errors: Problem[] };

const outcome = (row: any): Outcome => ({ id: row.id, status: row.status, uuid: row.uuid, long_id: row.long_id, validation_link: row.validation_link, errors: row.errors || [] });

const responseOf = (a: Answer) => (a.body && typeof a.body === 'object' ? a.body : { text: String(a.body || a.network || '').slice(0, 2000) });

export async function token(ctx: MyContext): Promise<string> {
  if (!ctx.client_id || !ctx.client_secret) throw new LoginError(400, `Add your MyInvois ${ctx.settings.environment} client ID and client secret on the Setup tab.`);
  return login(ctx.settings.environment, ctx.client_id, ctx.client_secret, ctx.settings.intermediary_tin);
}

export async function sendClaimed(db: SupabaseClient, tenant: string, ctx: MyContext, doc: Claimed, opts: { waitMs?: number } = {}): Promise<Outcome> {
  const record = async (data: Record<string, unknown>) => outcome(await mySrv(db, 'my_srv_result', { p_tenant: tenant, p_doc: doc.id, p_data: data }));
  if (ctx.is_demo) return record({ status: 'rejected', errors: [{ code: 'DEMO', plain: 'Demo companies never send anything to LHDN.' }] });
  if (doc.environment !== ctx.settings.environment) {
    return record({ status: 'rejected', errors: [{ code: 'ENVIRONMENT', plain: `This was made for the LHDN ${doc.environment}, but the company now uses ${ctx.settings.environment}. Send it again.` }] });
  }
  // A document LHDN already accepted for checking only needs its result read
  if (doc.submission_uid && doc.uuid) return pollClaimed(db, tenant, ctx, doc);
  if (!ctx.client_id || !ctx.client_secret) {
    return record({ status: 'failed', errors: [{ code: 'NO_LOGIN', plain: `Add your MyInvois ${doc.environment} client ID and client secret on the Setup tab. It goes out once they are saved.` }] });
  }

  const source = await mySrv<MySource>(db, 'my_srv_source', { p_tenant: tenant, p_doc: doc.id });
  let signer: Signer | null = null;
  if (ctx.cert && ctx.key) signer = { certPem: ctx.cert, keyPem: ctx.key };
  let packed;
  try {
    const built = buildDocument(ctx.settings, source, { docType: doc.doc_type as any, signer });
    packed = packDocument(built.document, source.number || doc.id);
    packed.version = built.version;
  } catch (err: any) {
    if (err instanceof BuildError) return record({ status: 'rejected', errors: err.problems.map((p) => ({ code: 'SETUP', plain: p })) });
    throw err;
  }

  let access: string;
  try { access = await token(ctx); }
  catch (err: any) {
    const status = err instanceof LoginError && (err.status === 400 || err.status === 401) ? 'rejected' : 'failed';
    return record({ status, version: packed.version, payload: packed.document, errors: [{ code: 'LOGIN', plain: err.message }] });
  }

  const a = await submitDocuments(doc.environment, access, [packed.submit]);
  const base = { version: packed.version, payload: packed.document, doc_hash: packed.submit.documentHash, http_status: a.status || null, response: responseOf(a) };
  if (a.status === 202 || (a.ok && a.body?.submissionUid)) {
    const accepted = (a.body?.acceptedDocuments || [])[0];
    const rejected = (a.body?.rejectedDocuments || [])[0];
    if (accepted?.uuid) {
      const row = await record({ ...base, status: 'submitted', submission_uid: a.body.submissionUid, uuid: accepted.uuid });
      if (opts.waitMs) return waitForResult(db, tenant, ctx, { ...doc, submission_uid: a.body.submissionUid, uuid: accepted.uuid }, opts.waitMs, row);
      return row;
    }
    return record({ ...base, status: 'rejected', submission_uid: a.body?.submissionUid, errors: problems(rejected?.error || rejected, 'LHDN didn’t accept the document.') });
  }
  if (retryable(a)) return record({ ...base, status: 'failed', errors: [{ code: `HTTP_${a.status}`, plain: a.network ? `Couldn’t reach LHDN: ${a.network}. It will be tried again.` : `LHDN is busy (HTTP ${a.status}). It will be tried again.` }] });
  if (a.status === 401) return record({ ...base, status: 'failed', errors: [{ code: 'LOGIN', plain: 'LHDN’s login expired. It will be tried again.' }] });
  return record({ ...base, status: 'rejected', errors: problems(a.body, `LHDN refused the submission (HTTP ${a.status}).`) });
}

async function waitForResult(db: SupabaseClient, tenant: string, ctx: MyContext, doc: Claimed, waitMs: number, last: Outcome): Promise<Outcome> {
  const until = Date.now() + waitMs;
  let result = last;
  while (Date.now() < until) {
    await new Promise((r) => setTimeout(r, 3000));
    result = await pollClaimed(db, tenant, ctx, doc);
    if (result.status !== 'submitted') return result;
  }
  return result;
}

// Reads LHDN's validation result for a submitted document
export async function pollClaimed(db: SupabaseClient, tenant: string, ctx: MyContext, doc: Claimed): Promise<Outcome> {
  const record = async (data: Record<string, unknown>) => outcome(await mySrv(db, 'my_srv_result', { p_tenant: tenant, p_doc: doc.id, p_data: data }));
  if (!doc.submission_uid || !doc.uuid) return record({ status: 'queued' });
  let access: string;
  try { access = await token(ctx); }
  catch (err: any) { return record({ status: 'submitted', errors: [{ code: 'LOGIN', plain: err.message }] }); }
  const a = await getSubmission(doc.environment, access, doc.submission_uid);
  if (!a.ok) return record({ status: 'submitted', http_status: a.status || null });
  const summary = (a.body?.documentSummary || []).find((s: any) => s.uuid === doc.uuid) || (a.body?.documentSummary || [])[0];
  const status = String(summary?.status || '').toLowerCase();
  if (status === 'valid') {
    if (!summary.longId) return record({ status: 'submitted' });
    return record({ status: 'valid', long_id: summary.longId, validated_at: summary.dateTimeValidated || null,
      validation_link: validationLink(doc.environment, doc.uuid, summary.longId), response: a.body });
  }
  if (status === 'invalid') {
    const d = await getDocumentDetails(doc.environment, access, doc.uuid);
    const steps = (d.body?.validationResults?.validationSteps || []).filter((s: any) => String(s.status).toLowerCase() === 'invalid');
    const errs = steps.flatMap((s: any) => problems(s.error, `${s.name || 'A validation step'} failed`));
    return record({ status: 'invalid', response: d.ok ? { submission: a.body, validationResults: d.body?.validationResults } : a.body,
      errors: errs.length ? errs : [{ code: 'INVALID', plain: 'LHDN marked it invalid. Open it on the MyInvois portal to see why.' }] });
  }
  if (status === 'cancelled') return record({ status: 'cancelled', cancel_reason: summary.documentStatusReason || 'Cancelled on the MyInvois portal' });
  return record({ status: 'submitted' });
}

export async function validateOwnTin(ctx: MyContext) {
  const { validateTin } = await import('./api');
  const access = await token(ctx);
  if (!ctx.settings.tin || !ctx.settings.id_value) return { ok: true, message: 'The login works. Add your TIN and registration number to check them too.' };
  const a = await validateTin(ctx.settings.environment, access, ctx.settings.tin, ctx.settings.id_type || 'BRN', ctx.settings.id_value);
  if (a.ok) return { ok: true, message: `The login works and LHDN recognises TIN ${ctx.settings.tin} with ${ctx.settings.id_type} ${ctx.settings.id_value}.` };
  if (a.status === 404 || a.status === 400) return { ok: false, message: `The login works, but LHDN doesn’t match TIN ${ctx.settings.tin} with ${ctx.settings.id_type} ${ctx.settings.id_value}. Check both on the Setup tab.` };
  return { ok: true, message: `The login works. LHDN couldn’t check the TIN just now (HTTP ${a.status}).` };
}
