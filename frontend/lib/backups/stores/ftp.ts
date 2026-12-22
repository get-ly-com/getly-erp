import { Client } from 'basic-ftp';
import { folderOf, hostAddress } from '../net';
import { RouteError } from '../../serverDb';
import type { Destination } from '../types';
import type { Store } from './index';

export function ftpStore(d: Destination): Store {
  const host = String(d.config.host);
  const run = async <T>(work: (c: Client) => Promise<T>): Promise<T> => {
    const client = new Client(30000);
    try {
      const { address } = await hostAddress(host);
      await client.access({ host: address, port: Number(d.config.port), user: String(d.config.user), password: d.secret || '',
        secure: d.config.secure === true, secureOptions: d.config.secure === true ? { servername: host, host } : undefined });
      return await work(client);
    } finally { client.close(); }
  };
  return {
    put: (f) => run(async (c) => {
      const folder = folderOf(d.config).join('/');
      if (folder) await c.ensureDir(folder);
      // Sent under another name first, so a cut connection never leaves half a backup that looks whole
      await c.uploadFrom(f.file, `${f.name}.part`);
      const size = await c.size(`${f.name}.part`).catch(() => f.size);
      if (size !== f.size) throw new RouteError('The file arrived incomplete');
      await c.rename(`${f.name}.part`, f.name);
      return { path: folder ? `${folder}/${f.name}` : f.name };
    }),
    get: (path, out) => run(async (c) => { await c.downloadTo(out, path); }),
    remove: (path) => run(async (c) => { await c.remove(path); }),
  };
}
