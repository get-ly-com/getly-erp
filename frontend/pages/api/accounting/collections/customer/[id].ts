import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, sendError, signedIn } from '@/lib/serverDb';

async function rpc<T>(db: any, name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.schema('accounting').rpc(name, args);
  if (error) throw new RouteError(error.message || 'That didn’t work', /not found/i.test(error.message) ? 404 : error.code === '42501' ? 403 : 400);
  return data as T;
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  try {
    if (req.method !== 'GET') throw new RouteError('GET only', 405);
    const { tenant, db } = signedIn(req);
    const customerId = String(req.query.id || '');

    if (!customerId.match(/^[0-9a-f-]{36}$/i)) {
      throw new RouteError('Invalid customer ID', 400);
    }

    const data = await rpc<any>(db, 'coll_customer', { p_tenant: tenant, p_customer: customerId });
    res.status(200).json(data);
  } catch (err) {
    sendError(res, err);
  }
}
