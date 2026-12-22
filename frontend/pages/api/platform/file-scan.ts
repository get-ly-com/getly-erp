import type { NextApiRequest, NextApiResponse } from 'next';
import type { SupabaseClient } from '@supabase/supabase-js';
import { RouteError, limit, subOf, tokenOf, userClient } from '@/lib/serverDb';
import { hostChecks, listFiles, scanBatch, type Source } from '@/lib/malware/server';
import type { ScanMode, ScanSettings } from '@/lib/malware/types';

// Platform admin file scanner (migration 8890). The database checks the admin and the two-step sign-in on every
// call, and every scan is written to the platform audit log before any file is read.
export const config = { maxDuration: 60, api: { bodyParser: { sizeLimit: '1mb' } } };

const MAX_BATCH = 25;
const MAX_PER_MINUTE = 1200; // small batches of small files go quickly
const MAX_LIST = 500;
const SHA = /^[0-9a-f]{64}$/;

const texts = (v: unknown, maxLength: number) => {
  if (!Array.isArray(v) || v.length > MAX_LIST) throw new RouteError(`Settings lists can hold up to ${MAX_LIST} lines`);
  return v.map((x) => {
    if (typeof x !== 'string' || x.length > maxLength) throw new RouteError('One of the settings is too long');
    return x;
  });
};

function readSettings(v: any): ScanSettings {
  if (!v || typeof v !== 'object') throw new RouteError('Settings are missing');
  return {
    extensions: texts(v.extensions, 30), onlyFolders: texts(v.onlyFolders, 300), skipPaths: texts(v.skipPaths, 300),
    customStrings: texts(v.customStrings, 200), trustedHashes: texts(v.trustedHashes, 64).filter((h) => SHA.test(h))
  };
}

const readMode = (v: unknown): ScanMode => {
  if (v !== 'normal' && v !== 'deep') throw new RouteError('Choose a normal or deep scan');
  return v;
};

async function ask<T>(db: SupabaseClient, name: string, args: Record<string, unknown> = {}): Promise<T> {
  const { data, error } = await db.rpc(name, args);
  if (!error) return data as T;
  if (error.code === 'PGRST202') throw new RouteError('Not switched on yet: database update 8890 has to be applied first', 503);
  if (error.code === '42501') throw new RouteError('Sign in with your two-step code first', 403);
  if (/^not found$/i.test(error.message)) throw new RouteError('Platform admins only', 403);
  throw new RouteError(error.code === 'P0001' ? error.message : 'Could not check your access. Please try again.', error.code === 'P0001' ? 400 : 502);
}

async function answer(req: NextApiRequest) {
  const token = tokenOf(req);
  if (!token) throw new RouteError('Sign in first', 401);
  limit(`file-scan:${subOf(token)}`, MAX_PER_MINUTE);
  const db = userClient(token);
  const body = req.body || {};
  if (body.action === 'host') {
    await ask(db, 'platform_admins');
    return { checks: await hostChecks() };
  }
  if (body.action === 'start') {
    const settings = readSettings(body.settings);
    const scan = await ask<number>(db, 'platform_file_scan_start', { p_source: body.source, p_mode: readMode(body.mode) });
    return { scan, ...(await listFiles(body.source as Source, { db, token, scan }, settings)) };
  }
  if (body.action === 'scan') {
    const settings = readSettings(body.settings);
    const mode = readMode(body.mode);
    const items = body.items;
    if (!Array.isArray(items) || !items.length || items.length > MAX_BATCH || items.some((i) => typeof i !== 'string' || i.length > 2000)) throw new RouteError('Send 1 to 25 files at a time');
    const source = await ask<Source>(db, 'platform_file_scan_check', { p_scan: body.scan });
    return scanBatch(source, token, items, mode, settings);
  }
  throw new RouteError('Unknown action');
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  try {
    if (req.method !== 'POST') throw new RouteError('Use POST', 405);
    res.status(200).json(await answer(req));
  } catch (err: any) {
    if (!(err instanceof RouteError)) console.error('File scan failed:', err?.message || err);
    res.status(err instanceof RouteError ? err.status : 500).json({ error: err instanceof RouteError ? err.message : 'The scan stopped because of a problem on the server' });
  }
}
