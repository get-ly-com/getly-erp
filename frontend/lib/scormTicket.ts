// Server only: the ticket that lets a sandboxed course frame load its own files.
//
// Course files are served with "Content-Security-Policy: sandbox" (no allow-same-origin), so the
// course runs in an opaque origin and its requests are treated as cross-site: cookies and sign-in
// headers can't be relied on. The launch page asks /api/scorm/ticket for a ticket and puts it in the
// path (/api/scorm/k/<ticket>/<company>/<course>/<file>), so every relative link inside the course
// carries it.
//
// A ticket is AES-256-GCM sealed (so the course's own scripts, which can read their URL, can't open or
// change it) and holds: the company, the course, the person, when it ends, and the person's sign-in
// token. It only ever opens files of that one course.
import { createCipheriv, createDecipheriv, createHmac, randomBytes } from 'crypto';
import { createClient, SupabaseClient } from '@supabase/supabase-js';
import { RouteError } from '@/lib/serverDb';

export type ScormTicket = {
  t: string;   // company
  c: string;   // course
  u: string;   // person (checked with the sign-in service when the ticket was made)
  e: number;   // the ticket ends (unix seconds)
  j: string;   // the person's sign-in token: files are read as them while it lasts
  x: number;   // when that sign-in token ends
};

export const TICKET_HOURS = 8;

// SCORM_TICKET_SECRET seals tickets; without it a key is derived from a secret the server already has.
const sealKey = () => {
  const own = process.env.SCORM_TICKET_SECRET || '';
  const base = own.length >= 32 ? own : (process.env.SUPABASE_SERVICE_ROLE_KEY || process.env.EINVOICE_SERVER_KEY || '');
  if (base.length < 32) throw new RouteError('Courses can’t be opened on this server yet. An administrator needs to set SCORM_TICKET_SECRET.', 503);
  return createHmac('sha256', base).update('getly-scorm-ticket-v1').digest();
};

export function sealTicket(claims: ScormTicket): string {
  const iv = randomBytes(12);
  const cipher = createCipheriv('aes-256-gcm', sealKey(), iv);
  const body = Buffer.concat([cipher.update(JSON.stringify(claims), 'utf8'), cipher.final()]);
  return Buffer.concat([iv, cipher.getAuthTag(), body]).toString('base64url');
}

export function openTicket(ticket: string): ScormTicket | null {
  try {
    if (!/^[A-Za-z0-9_-]{60,12000}$/.test(ticket)) return null;
    const raw = Buffer.from(ticket, 'base64url');
    const decipher = createDecipheriv('aes-256-gcm', sealKey(), raw.subarray(0, 12));
    decipher.setAuthTag(raw.subarray(12, 28));
    const claims = JSON.parse(Buffer.concat([decipher.update(raw.subarray(28)), decipher.final()]).toString('utf8')) as ScormTicket;
    if (!claims || typeof claims.t !== 'string' || typeof claims.c !== 'string' || typeof claims.u !== 'string' || !claims.u) return null;
    if (!Number(claims.e) || claims.e < Date.now() / 1000) return null;
    return claims;
  } catch (err) {
    if (err instanceof RouteError) throw err;
    return null;
  }
}

// Only used once the person's own sign-in token has run out while a long course is still open
let service: SupabaseClient | null | undefined;
export function serviceClient(): SupabaseClient | null {
  if (service !== undefined) return service;
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const key = process.env.SUPABASE_SERVICE_ROLE_KEY;
  service = url && key ? createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } }) : null;
  return service;
}

// Still a member of the company? Asked with the server's own key, remembered for a minute per instance.
const members = new Map<string, { ok: boolean; until: number }>();
export async function stillMember(db: SupabaseClient, tenant: string, user: string): Promise<boolean> {
  const key = `${tenant}:${user}`;
  const hit = members.get(key);
  if (hit && hit.until > Date.now()) return hit.ok;
  const { data, error } = await db.from('tenant_members').select('user_id').eq('tenant_id', tenant).eq('user_id', user).limit(1);
  // If the question can't be asked, the answer is no: the person restarts the player to carry on
  const ok = !error && Array.isArray(data) && data.length === 1;
  if (members.size > 5000) members.clear();
  members.set(key, { ok, until: Date.now() + 60000 });
  return ok;
}
