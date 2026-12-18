// File scanning (migration 8680), server side: take pending files from the database, read their bytes from
// storage with the service role, scan them here and write the answer back. Used by /api/security/file-scan.
import { createClient, type SupabaseClient } from '@supabase/supabase-js';
import { builtinEngine, scanFile, type ScanEngine } from './fileScan';
import { clamdEngine } from './fileScanClamd';

export type Job = { id: number; bucket: string; name: string; file_name: string; claimed_type: string | null; attempts: number; max_bytes: number | null };
export type Outcome = { id: number; status: 'pending' | 'clean' | 'quarantined'; reason: string | null };
export type RecordArgs = {
  p_id: number; p_status: 'clean' | 'quarantined' | 'error'; p_detected_type?: string | null; p_sha256?: string | null;
  p_reason?: string | null; p_findings?: unknown; p_engines?: string[]; p_error?: string | null;
};
export type ScanDeps = {
  claim(bucket: string | null, name: string | null, limit: number): Promise<Job[]>;
  download(bucket: string, name: string): Promise<Buffer>;
  record(args: RecordArgs): Promise<Outcome>;
  engines: ScanEngine[];
};

export function enginesFromEnv(env: Record<string, string | undefined> = process.env): ScanEngine[] {
  const engines: ScanEngine[] = [builtinEngine];
  const host = (env.FILE_SCAN_CLAMD_HOST || '').trim();
  if (host) engines.push(clamdEngine({ host, port: Number(env.FILE_SCAN_CLAMD_PORT) || 3310 }));
  return engines;
}

// One file: download, scan, record. A download or engine failure records 'error' (the file stays pending).
export async function scanJob(job: Job, deps: ScanDeps): Promise<Outcome> {
  let bytes: Buffer;
  try {
    bytes = await deps.download(job.bucket, job.name);
  } catch (err: any) {
    return deps.record({ p_id: job.id, p_status: 'error', p_error: `download: ${String(err?.message || err).slice(0, 200)}` });
  }
  const v = await scanFile({ bytes, fileName: job.file_name || job.name, claimedType: job.claimed_type, maxBytes: job.max_bytes }, deps.engines);
  return deps.record({
    p_id: job.id, p_status: v.status, p_detected_type: v.kind, p_sha256: v.sha256, p_reason: v.reason,
    p_findings: v.findings.map(({ code, reason, block }) => ({ code, reason, block })), p_engines: v.engines, p_error: v.error
  });
}

// Everything pending, a few at a time, until the time budget runs out
export async function sweep(deps: ScanDeps, budgetMs = 45000, batch = 5): Promise<{ scanned: number; quarantined: number }> {
  const until = Date.now() + budgetMs;
  let scanned = 0;
  let quarantined = 0;
  while (Date.now() < until) {
    const jobs = await deps.claim(null, null, batch);
    if (!jobs.length) break;
    for (const job of jobs) {
      const out = await scanJob(job, deps);
      scanned += 1;
      if (out.status === 'quarantined') quarantined += 1;
    }
  }
  return { scanned, quarantined };
}

let service: SupabaseClient | null | undefined;
const serviceClient = () => {
  if (service !== undefined) return service;
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const key = process.env.SUPABASE_SERVICE_ROLE_KEY;
  service = url && key ? createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } }) : null;
  return service;
};

// Real dependencies, or null when this server has no service role key (files then stay pending).
export function serviceDeps(): ScanDeps | null {
  const db = serviceClient();
  if (!db) return null;
  const sec = () => db.schema('grc'); // exposed schema; these two functions are service_role only
  return {
    engines: enginesFromEnv(),
    async claim(bucket, name, limit) {
      const { data, error } = await sec().rpc('file_scan_srv_claim', { p_bucket: bucket, p_name: name, p_limit: limit });
      if (error) throw new Error(error.message);
      return (data || []) as Job[];
    },
    async download(bucket, name) {
      const { data, error } = await db.storage.from(bucket).download(name);
      if (error || !data) throw new Error(error?.message || 'not found');
      return Buffer.from(await data.arrayBuffer());
    },
    async record(args) {
      const { data, error } = await sec().rpc('file_scan_srv_record', args);
      if (error) throw new Error(error.message);
      return data as Outcome;
    }
  };
}
