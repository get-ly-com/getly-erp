import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, sendError, signedIn } from '@/lib/serverDb';

async function rpc<T>(db: any, name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.schema('accounting').rpc(name, args);
  if (error) throw new RouteError(error.message || 'That didn’t work', /not found/i.test(error.message) ? 404 : error.code === '42501' ? 403 : 400);
  return data as T;
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  try {
    if (req.method !== 'POST') throw new RouteError('POST only', 405);
    const { tenant, db } = signedIn(req);

    await rpc<void>(db, 'coll_save_settings', {
      p_tenant: tenant,
      p_data: req.body || {}
    });

    res.status(200).json({ ok: true });
  } catch (err) {
    sendError(res, err);
  }
}
