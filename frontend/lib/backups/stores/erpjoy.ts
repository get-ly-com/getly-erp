import { send, statusProblem } from '../net';
import { RouteError } from '../../serverDb';
import { LIMITS, sizeText } from '../types';
import type { Access, Store } from './index';

export const BUCKET = 'company-backups';
const encode = (path: string) => path.split('/').map(encodeURIComponent).join('/');

// This server holds no master key. The pass, made for one job, opens only that company's folder (backup.file_pass).
export function storageCall(access: Access) {
  const base = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const key = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  if (!base || !key) throw new RouteError('ErpJoy isn’t set up on this server yet', 503);
  const headers = { apikey: key, authorization: `Bearer ${key}`, 'x-backup-pass': access.pass };
  return {
    read: (bucket: string, path: string) => ({ url: `${base}/storage/v1/object/authenticated/${bucket}/${encode(path)}`, headers }),
    write: (bucket: string, path: string) => ({ url: `${base}/storage/v1/object/${bucket}/${encode(path)}`, headers }),
  };
}

export function erpjoyStore(access: Access): Store {
  const at = storageCall(access);
  return {
    async put(f) {
      if (f.size > LIMITS.erpjoy) throw new RouteError(`This backup is ${sizeText(f.size)}. ErpJoy storage takes up to ${sizeText(LIMITS.erpjoy)}, so add another storage for it.`);
      const path = `${access.tenant}/${f.name}`;
      const { url, headers } = at.write(BUCKET, path);
      const put = () => send(url, { method: 'POST', headers: { ...headers, 'content-type': 'application/octet-stream' }, file: f.file, size: f.size, own: true });
      let r = await put();
      // Left by a try that stopped halfway. It holds an earlier moment, so it is replaced and never taken for this one.
      if (r.status !== 200 && /already exists|Duplicate/i.test(r.text)) { await send(url, { method: 'DELETE', headers, own: true }); r = await put(); }
      if (r.status !== 200) throw new RouteError(statusProblem(r.status));
      return { path };
    },
    async get(path, out) {
      const { url, headers } = at.read(BUCKET, path);
      const r = await send(url, { method: 'GET', headers, out, own: true });
      if (r.status !== 200) throw new RouteError(r.status === 400 || r.status === 404 ? 'That backup file is no longer there' : statusProblem(r.status));
    },
    async remove(path) {
      const { url, headers } = at.write(BUCKET, path);
      const r = await send(url, { method: 'DELETE', headers, own: true });
      if (r.status !== 200 && r.status !== 404) throw new RouteError(statusProblem(r.status));
    },
  };
}
