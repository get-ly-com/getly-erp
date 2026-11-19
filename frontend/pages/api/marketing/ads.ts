import type { NextApiRequest, NextApiResponse } from 'next';
import { PLATFORMS, Platform, PlatformError, Connection, Person } from '@/lib/adPlatforms';
import { RouteError, limit, sendError, signedIn, subOf } from '@/lib/serverDb';
import { noStore, serverRpc } from '@/lib/serverRpc';
import { serverKey } from '@/lib/waServer';

// POST /api/marketing/ads
//   { action: 'check', platform }                      owners/admins: test the saved keys
//   { action: 'sync', platform, name, audience }       editors: push a segment to the ad account
// The person's sign-in token proves who they are; the server key then fetches the company's keys
// from Vault. Keys never go back to the browser.

export const config = { maxDuration: 60 };
const NAMES = Object.keys(PLATFORMS);

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  noStore(res);
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  try {
    const key = serverKey();
    if (!key) throw new RouteError('Ad syncing isn’t switched on for this server yet', 503);
    const { token, tenant, db } = signedIn(req);
    limit(`ads:${subOf(token)}`, 10);
    const platform = String(req.body?.platform || '') as Platform;
    if (!NAMES.includes(platform)) throw new RouteError('Unknown platform', 400);

    if (req.body?.action === 'check') {
      const { data: ok, error } = await db.schema('marketing').rpc('ad_can_check', { p_tenant: tenant, p_platform: platform });
      if (error) throw new RouteError(error.message || 'Not allowed', 403);
      if (!ok) throw new RouteError('Connect this ad account first', 400);
      const conn = await serverRpc<Connection>('ad_srv_connection', { p_key: key, p_tenant: tenant, p_platform: platform });
      if (!conn.ok) throw new RouteError(conn.error, conn.status);
      try {
        const name = await PLATFORMS[platform].check(conn.data);
        await serverRpc('ad_srv_checked', { p_key: key, p_tenant: tenant, p_platform: platform, p_ok: true, p_name: name, p_error: null });
        return res.status(200).json({ ok: true, account_name: name });
      } catch (err: any) {
        const msg = err instanceof PlatformError ? err.message : 'The check failed';
        await serverRpc('ad_srv_checked', { p_key: key, p_tenant: tenant, p_platform: platform, p_ok: false, p_name: null, p_error: msg });
        return res.status(200).json({ ok: false, error: msg });
      }
    }

    if (req.body?.action === 'sync') {
      const { data: syncId, error } = await db.schema('marketing').rpc('ad_sync_start', {
        p_tenant: tenant, p_platform: platform, p_name: String(req.body?.name || '').slice(0, 100), p_audience: req.body?.audience || {}
      });
      if (error) throw new RouteError(error.message || 'Not allowed', error.code === '42501' ? 403 : 400);
      const job = await serverRpc<{ id: string; name: string; remote_id: string | null; rows: Person[]; connection: Connection }>('ad_srv_job', { p_key: key, p_sync: syncId });
      if (!job.ok) throw new RouteError(job.error, job.status);
      const { name, remote_id, rows, connection } = job.data;
      try {
        if (!rows.length) throw new PlatformError('Nobody in this segment has an email or phone yet');
        const out = await PLATFORMS[platform].sync(connection, name, rows, remote_id);
        await serverRpc('ad_srv_result', { p_key: key, p_sync: syncId, p_ok: true, p_remote: out.remoteId, p_uploaded: out.uploaded, p_error: null });
        return res.status(200).json({ ok: true, uploaded: out.uploaded, matched: rows.length, remote_id: out.remoteId });
      } catch (err: any) {
        const msg = err instanceof PlatformError ? err.message : `The sync failed: ${err?.message || 'unknown error'}`;
        await serverRpc('ad_srv_result', { p_key: key, p_sync: syncId, p_ok: false, p_remote: null, p_uploaded: 0, p_error: msg });
        return res.status(200).json({ ok: false, error: msg });
      }
    }
    throw new RouteError('Unknown action', 400);
  } catch (err) {
    return sendError(res, err);
  }
}
