import { createHash } from 'crypto';
import { createReadStream } from 'fs';
import { pipeline } from 'stream/promises';
import { Client, type SFTPWrapper } from 'ssh2';
import { folderOf, hostAddress } from '../net';
import { RouteError } from '../../serverDb';
import type { Destination } from '../types';
import type { Store } from './index';

const ask = <T>(call: (cb: (err: any, value?: any) => void) => void) => new Promise<T>((ok, no) => call((err, value) => (err ? no(err) : ok(value as T))));

export function sftpStore(d: Destination): Store {
  const run = async <T>(work: (s: SFTPWrapper) => Promise<T>): Promise<{ value: T; hostKey: string }> => {
    const { address } = await hostAddress(String(d.config.host));
    const client = new Client();
    let hostKey = '';
    let changed = false;
    try {
      const value = await new Promise<T>((resolve, reject) => {
        client.on('error', (err) => reject(changed
          ? new RouteError('This server’s identity has changed since the first backup. If you changed the server, choose “Trust the new server” on this storage. If not, ask whoever runs it.') : err));
        client.on('close', () => reject(Object.assign(new Error('closed'), { code: 'ECONNRESET' })));
        client.on('ready', () => { ask<SFTPWrapper>((cb) => client.sftp(cb)).then(work).then(resolve, reject); });
        client.connect({
          host: address, port: Number(d.config.port), username: String(d.config.user), readyTimeout: 20000, keepaliveInterval: 15000,
          ...(d.config.auth === 'key' ? { privateKey: d.secret || '' } : { password: d.secret || '' }),
          // The server's identity is remembered the first time and has to match from then on
          hostVerifier: (key: Buffer) => {
            hostKey = `SHA256:${createHash('sha256').update(key).digest('base64').replace(/=+$/, '')}`;
            changed = !!d.host_key && d.host_key !== hostKey;
            return !changed;
          },
        });
      });
      return { value, hostKey };
    } finally { client.end(); }
  };
  return {
    async put(f) {
      const { value, hostKey } = await run(async (s) => {
        let folder = String(d.config.folder || '').startsWith('/') ? '/' : '';
        for (const part of folderOf(d.config)) {
          folder += part;
          const at = folder;
          await ask((cb) => s.stat(at, cb)).catch(() => ask((cb) => s.mkdir(at, cb)));
          folder += '/';
        }
        const path = folder + f.name;
        await pipeline(createReadStream(f.file), s.createWriteStream(`${path}.part`));
        const { size } = await ask<{ size: number }>((cb) => s.stat(`${path}.part`, cb));
        if (size !== f.size) throw new RouteError('The file arrived incomplete');
        await ask((cb) => s.unlink(path, cb)).catch(() => undefined);
        await ask((cb) => s.rename(`${path}.part`, path, cb));
        return path;
      });
      return { path: value, hostKey };
    },
    async get(path, out) { await run((s) => pipeline(s.createReadStream(path), out)); },
    async remove(path) { await run((s) => ask((cb) => s.unlink(path, cb))); },
  };
}
