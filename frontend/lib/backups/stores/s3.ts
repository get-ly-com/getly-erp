import { AwsClient } from 'aws4fetch';
import { folderOf, send, statusProblem } from '../net';
import { RouteError } from '../../serverDb';
import type { Destination } from '../types';
import type { Store } from './index';

const EMPTY = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';

export function s3Store(d: Destination): Store {
  const region = String(d.config.region);
  const base = String(d.config.endpoint || `https://s3.${region}.amazonaws.com`);
  const aws = new AwsClient({ accessKeyId: String(d.config.access_key), secretAccessKey: d.secret || '', service: 's3', region });
  const signed = async (method: string, path: string, sha256: string) => {
    const url = `${base}/${d.config.bucket}/${path.split('/').map(encodeURIComponent).join('/')}`;
    const req = await aws.sign(url, { method, headers: { 'x-amz-content-sha256': sha256 } });
    return { url: req.url, headers: Object.fromEntries(req.headers.entries()) };
  };
  const need = (status: number, fine: number[]) => { if (!fine.includes(status)) throw new RouteError(statusProblem(status)); };
  return {
    async put(f) {
      const path = [...folderOf(d.config), f.name].join('/');
      const { url, headers } = await signed('PUT', path, f.sha256);
      need((await send(url, { method: 'PUT', headers, file: f.file, size: f.size })).status, [200]);
      return { path };
    },
    async get(path, out) { const { url, headers } = await signed('GET', path, EMPTY); need((await send(url, { method: 'GET', headers, out })).status, [200]); },
    async remove(path) { const { url, headers } = await signed('DELETE', path, EMPTY); need((await send(url, { method: 'DELETE', headers })).status, [200, 204, 404]); },
  };
}
