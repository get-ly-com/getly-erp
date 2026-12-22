// Server only. One small interface over every place a backup can be kept. Email is not here: nothing can be read back from it.
import type { Writable } from 'stream';
import type { Destination } from '../types';
import { RouteError } from '../../serverDb';
import { erpjoyStore } from './erpjoy';
import { ftpStore } from './ftp';
import { s3Store } from './s3';
import { sftpStore } from './sftp';
import { webdavStore } from './webdav';

export type LocalFile = { file: string; name: string; size: number; sha256: string };
export type Store = {
  put(f: LocalFile): Promise<{ path: string; hostKey?: string }>;
  get(path: string, out: Writable): Promise<void>;
  remove(path: string): Promise<void>;
};
export type Access = { tenant: string; pass: string };

export function openStore(d: Destination, access: Access): Store {
  switch (d.kind) {
    case 'erpjoy': return erpjoyStore(access);
    case 'ftp': return ftpStore(d);
    case 'sftp': return sftpStore(d);
    case 'webdav': return webdavStore(d);
    case 's3': return s3Store(d);
    default: throw new RouteError('Backups can’t be read back from email');
  }
}
