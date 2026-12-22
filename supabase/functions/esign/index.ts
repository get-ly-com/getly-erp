// Supabase Edge Function "esign": the signer's side of ErpJoy e-signatures.
//   POST { action: 'open',    token, proof? }                          -> document details + a 30-minute link to the PDF
//   POST { action: 'code',    token }                                  -> emails a 6-digit code, when the sender asked for one
//   POST { action: 'check',   token, code }                            -> checks the code, returns the proof used by open and submit
//   POST { action: 'download', token }                                 -> the signed copy, only if it still matches its SHA-256
//   POST { action: 'submit',  token, values, kind, consent: true }      -> signs; when the last signer signs, builds the signed copy
//   POST { action: 'decline', token, reason }                          -> declines
//   POST { action: 'finalize', request, key }                          -> (server key) rebuild a signed copy that failed
// The signer is not a ErpJoy user, so this runs with the service role inside Supabase, and records the real client IP and
// browser from the request (not from the page). Everything is logged in docs.sign_events by the database functions.
//
// The signed copy: the original PDF (its SHA-256 is checked first, so a changed file is refused), every field stamped at
// its place, and a "Certificate of completion" page with the request, the original file's SHA-256, each signer's name,
// email, time, IP, browser and consent, and the full event log. The final file's SHA-256 is saved by docs.sign_finalized.
import { createClient } from 'npm:@supabase/supabase-js@2.45.4';
import { PDFDocument, StandardFonts, rgb, type PDFFont, type PDFPage } from 'npm:pdf-lib@1.17.1';

const db = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
const BUCKET = 'docs-files';
// Signing links open on app.erpjoy.com and on companies' own addresses (migration 9060). Every call carries its own secret
// token in the body and nothing is read from cookies, so another site gains nothing by calling this.
const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info'
};
const json = (req: Request, body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });

// The real client address: Supabase's edge puts it in x-forwarded-for (first entry)
const clientIp = (req: Request) => (req.headers.get('x-forwarded-for') || req.headers.get('cf-connecting-ip') || '').split(',')[0].trim().slice(0, 64) || null;
const clientAgent = (req: Request) => (req.headers.get('user-agent') || '').slice(0, 400) || null;

async function rpc<T = any>(name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.schema('docs').rpc(name, args);
  if (error) throw new Error(error.message);
  return data as T;
}
async function sha256Hex(bytes: Uint8Array) {
  const digest = await crypto.subtle.digest('SHA-256', bytes);
  return Array.from(new Uint8Array(digest)).map((b) => b.toString(16).padStart(2, '0')).join('');
}

// Standard PDF fonts only cover Latin-1; anything else becomes "?" rather than failing the whole document
const latin1 = (s: unknown) => String(s ?? '').replace(/[^\x20-\x7e\xa0-\xff]/g, '?');
function wrap(text: string, font: PDFFont, size: number, width: number) {
  const words = latin1(text).split(/\s+/), lines: string[] = [];
  let line = '';
  for (const w of words) {
    const next = line ? `${line} ${w}` : w;
    if (font.widthOfTextAtSize(next, size) > width && line) { lines.push(line); line = w; } else line = next;
  }
  if (line) lines.push(line);
  return lines.length ? lines : [''];
}
const when = (v: unknown) => (v ? new Date(String(v)).toISOString().replace('T', ' ').slice(0, 19) + ' UTC' : '—');

async function finalize(requestId: string) {
  const audit = await rpc<any>('sign_audit', { p_request: requestId });
  if (!audit || audit.status !== 'completed') throw new Error('This request is not complete');
  if (audit.final_document_id) return { already: true };
  const { data: file, error: dlErr } = await db.storage.from(BUCKET).download(audit.source_path);
  if (dlErr || !file) throw new Error(`The original file could not be read: ${dlErr?.message || 'missing'}`);
  const original = new Uint8Array(await file.arrayBuffer());
  const originalSha = await sha256Hex(original);
  if (audit.source_sha256 && audit.source_sha256 !== originalSha) {
    throw new Error('The original file has changed since it was sent for signing (SHA-256 does not match); the signed copy was not made');
  }

  const pdf = await PDFDocument.load(original, { ignoreEncryption: false });
  const helv = await pdf.embedFont(StandardFonts.Helvetica);
  const bold = await pdf.embedFont(StandardFonts.HelveticaBold);
  const oblique = await pdf.embedFont(StandardFonts.HelveticaOblique);
  const pages = pdf.getPages();

  // Stamp every filled field at its place (positions are fractions of the page from the top-left)
  for (const f of audit.fields || []) {
    if (!f.value) continue;
    const page = pages[Math.max(0, Math.min(pages.length - 1, Number(f.page || 1) - 1))];
    const { width: W, height: H } = page.getSize();
    const x = Number(f.x) * W, w = Number(f.w) * W, h = Number(f.h) * H;
    const y = H - (Number(f.y) + Number(f.h)) * H;
    if ((f.kind === 'signature' || f.kind === 'initials') && String(f.value).startsWith('data:image/png;base64,')) {
      const png = await pdf.embedPng(Uint8Array.from(atob(String(f.value).split(',')[1]), (c) => c.charCodeAt(0)));
      const scale = Math.min(w / png.width, h / png.height);
      page.drawImage(png, { x, y: y + (h - png.height * scale) / 2, width: png.width * scale, height: png.height * scale });
    } else {
      const font = f.kind === 'signature' || f.kind === 'initials' ? oblique : helv;
      const text = f.kind === 'checkbox' ? (f.value === 'yes' ? 'X' : '') : latin1(f.value);
      let size = Math.min(h * 0.7, f.kind === 'signature' ? 22 : 11);
      while (size > 6 && font.widthOfTextAtSize(text, size) > w) size -= 0.5;
      page.drawText(text, { x: x + 2, y: y + (h - size) / 2, size, font, color: rgb(0.05, 0.1, 0.35) });
    }
  }

  // Certificate of completion
  const signers: any[] = audit.signers || [];
  const events: any[] = audit.events || [];
  const checks: any[] = (await rpc<any[]>('sign_verify_evidence', { p_request: requestId })) || [];
  let cert: PDFPage = pdf.addPage([595.28, 841.89]);
  const M = 48, width = 595.28 - M * 2;
  let y = 841.89 - M;
  const newPageIfNeeded = (need: number) => { if (y - need < M) { cert = pdf.addPage([595.28, 841.89]); y = 841.89 - M; } };
  const line = (text: string, opts: { size?: number; font?: PDFFont; color?: [number, number, number]; gap?: number } = {}) => {
    const size = opts.size ?? 9.5, font = opts.font ?? helv;
    for (const l of wrap(text, font, size, width)) {
      newPageIfNeeded(size + 4);
      cert.drawText(l, { x: M, y: y - size, size, font, color: rgb(...(opts.color ?? [0.1, 0.1, 0.12])) });
      y -= size + 3;
    }
    y -= opts.gap ?? 0;
  };
  const rule = () => { newPageIfNeeded(12); cert.drawLine({ start: { x: M, y: y - 4 }, end: { x: M + width, y: y - 4 }, thickness: 0.6, color: rgb(0.8, 0.82, 0.86) }); y -= 12; };

  line('Certificate of completion', { size: 18, font: bold, gap: 4 });
  line(`${latin1(audit.company)} · electronic signatures by ErpJoy`, { color: [0.4, 0.42, 0.46], gap: 8 });
  line(`Document: ${latin1(audit.title)}${audit.document_name ? ` (${latin1(audit.document_name)})` : ''}`, { font: bold });
  line(`Request ID: ${audit.id}`);
  line(`The document was supplied by ${latin1(audit.company)}. ErpJoy does not check what it says.`);
  line(`Original file SHA-256: ${originalSha}`);
  line(`Created ${when(audit.created_at)} · sent ${when(audit.sent_at)} · completed ${when(audit.completed_at)}`, { gap: 6 });
  line('This page records who signed, when, from where and how. The SHA-256 of this signed file is recorded in ErpJoy when it is saved, so any later change to the file can be detected.', { color: [0.4, 0.42, 0.46], gap: 6 });
  rule();
  line(`Signers (${signers.length})`, { size: 12, font: bold, gap: 2 });
  for (const s of signers) {
    line(`${s.position}. ${latin1(s.name)} <${latin1(s.email || 'no email')}>`, { font: bold });
    line(`Status: ${s.status} · opened ${when(s.viewed_at)} · signed ${when(s.signed_at)}`);
    line(`Signature: ${s.signature_kind === 'drawn' ? 'drawn' : s.signature_kind === 'typed' ? 'typed' : s.signature_kind === 'recorded' ? 'recorded by the sender' : '—'} · IP address: ${latin1(s.ip || '—')}`);
    line(`Browser: ${latin1(s.user_agent || '—')}`, { color: [0.4, 0.42, 0.46] });
    const check = checks.find((c) => c.signer_id === s.id);
    if (check?.verified_at) line(`Identity: confirmed a code emailed to ${latin1(check.destination)} on ${when(check.verified_at)}`);
    if (s.signature_kind !== 'recorded') line('Agreed to use electronic records and signatures before signing.', { color: [0.4, 0.42, 0.46] });
    y -= 6;
  }
  rule();
  line(`Event log (${events.length})`, { size: 12, font: bold, gap: 2 });
  for (const e of events) {
    line(`${when(e.at)}  ${latin1(e.event)}${e.signer ? ` · ${latin1(e.signer)}` : ''}${e.ip ? ` · IP ${latin1(e.ip)}` : ''}`, { font: bold, size: 9 });
    if (e.detail) line(latin1(e.detail), { size: 9, color: [0.3, 0.32, 0.36], gap: 2 });
  }

  pdf.setTitle(`${latin1(audit.title)} (signed)`);
  pdf.setProducer('ErpJoy e-signatures');
  const signed = await pdf.save();
  const finalSha = await sha256Hex(signed);
  const path = `${audit.tenant_id}/signed/${audit.id}.pdf`;
  const { error: upErr } = await db.storage.from(BUCKET).upload(path, signed, { contentType: 'application/pdf', upsert: true });
  if (upErr) throw new Error(`The signed copy could not be saved: ${upErr.message}`);
  const doc = await rpc('sign_finalized', { p_request: audit.id, p_path: path, p_sha: finalSha, p_size: signed.length });
  return { document: doc, sha256: finalSha };
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  if (req.method !== 'POST') return json(req, { error: 'Use POST' }, 405);
  let body: any;
  try { body = await req.json(); } catch { return json(req, { error: 'Send JSON' }, 400); }
  const token = String(body?.token || '');
  try {
    if (['open', 'submit', 'decline', 'download'].includes(body.action)) {
      // A signer who must pass an emailed code sees and does nothing until they have, also after signing
      const check = await rpc<any>('sign_verify_state', { p_token: token, p_proof: String(body.proof || '') });
      if (check?.gate) {
        if (body.action !== 'open') return json(req, { error: 'Confirm it is you with the emailed code first' }, 403);
        return json(req, { state: 'verify', title: check.title, company: check.company, destination: check.destination, code_active: check.code_active, signed: !!check.signed, signer: { name: check.signer_name } });
      }
    }
    if (body.action === 'code') return json(req, await rpc('sign_verify_send', { p_token: token, p_ip: clientIp(req), p_agent: clientAgent(req) }));
    if (body.action === 'check') {
      return json(req, await rpc('sign_verify_check', { p_token: token, p_code: String(body.code || ''), p_ip: clientIp(req), p_agent: clientAgent(req) }));
    }
    if (body.action === 'download') {
      const file = await rpc<any>('sign_download_info', { p_token: token });
      if (!file?.path) return json(req, { error: 'The signed copy isn’t ready yet. Try again in a few minutes.' }, 404);
      const { data, error } = await db.storage.from(BUCKET).download(file.path);
      if (error || !data) return json(req, { error: 'The signed copy could not be read. Ask the sender for it.' }, 502);
      const bytes = new Uint8Array(await data.arrayBuffer());
      const ok = !!file.sha256 && await sha256Hex(bytes) === file.sha256;
      await rpc('sign_download_log', { p_token: token, p_ok: ok, p_ip: clientIp(req), p_agent: clientAgent(req) });
      if (!ok) return json(req, { error: 'This file no longer matches the copy that was signed, so it can’t be downloaded. Ask the sender about it.' }, 409);
      return new Response(bytes, { headers: { ...CORS, 'Content-Type': 'application/pdf', 'Content-Disposition': 'attachment; filename="signed.pdf"', 'Cache-Control': 'no-store' } });
    }
    if (body.action === 'open') {
      const copy = await rpc<any>('sign_download_info', { p_token: token });
      if (copy?.kind === 'copy') return json(req, { state: 'copy', title: copy.title, company: copy.company, completed_at: copy.completed_at, signer: { name: copy.name }, can_download: true });
      const info = await rpc<any>('sign_open', { p_token: token, p_ip: clientIp(req), p_agent: clientAgent(req) });
      if (!info) return json(req, { error: 'This signing link isn’t valid. Ask the sender for a new one.' }, 404);
      let url: string | null = null;
      if (info.source_path && ['ready', 'waiting', 'signed'].includes(info.state)) {
        const { data } = await db.storage.from(BUCKET).createSignedUrl(info.source_path, 1800);
        url = data?.signedUrl || null;
      }
      delete info.source_path; delete info.tenant_id;
      return json(req, { ...info, document_url: url, can_download: !!copy?.path });
    }
    if (body.action === 'submit') {
      if (body.consent !== true) return json(req, { error: 'Tick the box to agree to sign electronically first' }, 400);
      const out = await rpc<any>('sign_submit', { p_token: token, p_values: body.values || {}, p_kind: body.kind, p_ip: clientIp(req), p_agent: clientAgent(req) });
      if (out?.completed) {
        try { await finalize(out.request_id); } catch (err) {
          await rpc('sign_final_failed', { p_request: out.request_id, p_error: String((err as Error).message).slice(0, 500) }).catch(() => undefined);
        }
      }
      return json(req, { ok: true, completed: !!out?.completed });
    }
    if (body.action === 'decline') {
      await rpc('sign_decline', { p_token: token, p_reason: String(body.reason || '').slice(0, 500), p_ip: clientIp(req), p_agent: clientAgent(req) });
      return json(req, { ok: true });
    }
    if (body.action === 'finalize') {
      // Retry for a request whose signed copy failed; only ErpJoy's server can ask (same key as the documents server key)
      const { data: ok } = await db.schema('docs').rpc('sign_server_key_ok', { p_key: String(body.key || '') });
      if (!ok) return json(req, { error: 'Not allowed' }, 403);
      return json(req, { ok: true, ...(await finalize(String(body.request || ''))) });
    }
    return json(req, { error: 'Unknown action' }, 400);
  } catch (err) {
    return json(req, { error: (err as Error).message || 'Something went wrong' }, 400);
  }
});
