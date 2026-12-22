import { folderOf, send, statusProblem } from '../net';
import { RouteError } from '../../serverDb';
import type { Destination } from '../types';
import type { Store } from './index';

export function webdavStore(d: Destination): Store {
  const base = String(d.config.url);
  const headers: Record<string, string> = d.config.user ? { authorization: `Basic ${Buffer.from(`${d.config.user}:${d.secret || ''}`).toString('base64')}` } : {};
  const at = (path: string) => `${base}/${path.split('/').map(encodeURIComponent).join('/')}`;
  const need = (status: number, fine: number[]) => { if (!fine.includes(status)) throw new RouteError(statusProblem(status)); };
  return {
    async put(f) {
      const parts = folderOf(d.config);
      for (let i = 1; i <= parts.length; i++) {
        // 405 means the folder is already there
        const r = await send(`${at(parts.slice(0, i).join('/'))}/`, { method: 'MKCOL', headers });
        need(r.status, [200, 201, 204, 301, 405]);
      }
      const path = [...parts, f.name].join('/');
      const r = await send(at(path), { method: 'PUT', headers: { ...headers, 'content-type': 'application/octet-stream' }, file: f.file, size: f.size });
      need(r.status, [200, 201, 204]);
      return { path };
    },
    async get(path, out) { need((await send(at(path), { method: 'GET', headers, out })).status, [200]); },
    async remove(path) { need((await send(at(path), { method: 'DELETE', headers })).status, [200, 202, 204, 404]); },
  };
}
