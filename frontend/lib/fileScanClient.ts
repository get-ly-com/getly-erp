// File scanning (migration 8680), browser side. Every storage upload made through getSupabase() asks the
// server to check the file straight away, so it can be opened a moment later. A file found dangerous turns the
// upload into an error with the reason, so the screen that uploaded it shows "not added" and does not link it.
// No file content is sent here: the server reads the stored file itself.

// Must match security.file_scan_buckets in 8680_file_scan.sql
export const SCANNED_BUCKETS = new Set([
  'record-files', 'hr-documents', 'hr-receipts', 'bill-inbox', 'spend-receipts', 'petty-cash', 'seller-kyc',
  'vendor-evidence', 'discuss-files', 'docs-files', 'email-attachments', 'field-photos', 'site-diary',
  'industry-records', 'project-files', 'meeting-audio'
]);

export type ScanAnswer = { status: 'clean' | 'pending' | 'quarantined' | 'not_waiting'; reason?: string | null };
const WAIT_MS = 25000;

export async function requestScan(bucket: string, name: string, fetcher: typeof fetch = fetch, waitMs = WAIT_MS): Promise<ScanAnswer> {
  const stop = new AbortController();
  const timer = setTimeout(() => stop.abort(), waitMs);
  try {
    const res = await fetcher('/api/security/file-scan', {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ bucket, name }), signal: stop.signal
    });
    if (!res.ok) return { status: 'pending' };
    const body = await res.json();
    return { status: body?.status || 'pending', reason: body?.reason ?? null };
  } catch {
    // Slow or offline: the file stays waiting and the server checks it on its next round
    return { status: 'pending' };
  } finally {
    clearTimeout(timer);
  }
}

export class FileBlockedError extends Error {
  constructor(reason: string) {
    super(`This file was blocked for safety. ${reason}`.trim());
    this.name = 'FileBlockedError';
  }
}

type Uploadable = { upload: (path: string, body: any, options?: any) => Promise<{ data: any; error: any }> };
type StorageLike = { from: (bucket: string) => any };

// Wraps storage.from(bucket).upload for the scanned buckets. Returns the same storage object.
export function scanUploads<T extends StorageLike>(storage: T, fetcher?: typeof fetch): T {
  const marked = storage as T & { __fileScan?: boolean };
  if (marked.__fileScan) return storage;
  const from = storage.from.bind(storage);
  marked.from = ((bucket: string) => {
    const api = from(bucket) as Uploadable;
    if (!SCANNED_BUCKETS.has(bucket)) return api;
    const upload = api.upload.bind(api);
    api.upload = async (path, body, options) => {
      const result = await upload(path, body, options);
      if (result.error) return result;
      const answer = await requestScan(bucket, result.data?.path || path, fetcher);
      if (answer.status === 'quarantined') return { data: null, error: new FileBlockedError(answer.reason || '') };
      return result;
    };
    return api;
  }) as T['from'];
  marked.__fileScan = true;
  return storage;
}
