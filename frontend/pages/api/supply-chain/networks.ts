import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, signedIn } from '@/lib/serverDb';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'GET') return res.status(405).json({ error: 'Use GET' });

  try {
    const { token, tenant, db } = signedIn(req);

    // Get supply chain networks for the tenant
    const { data, error } = await db
      .schema('supply_chain')
      .from('networks')
      .select('id, name, product_category, status, tier_depth, total_supplier_count, created_at')
      .eq('tenant_id', tenant)
      .eq('status', 'active')
      .order('created_at', { ascending: false });

    if (error) throw new RouteError(error.message);

    return res.status(200).json(data || []);
  } catch (err: any) {
    return res.status(err.status || 500).json({ error: err.message });
  }
}
