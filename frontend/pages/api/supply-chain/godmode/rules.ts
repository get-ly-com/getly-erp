import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, signedIn } from '@/lib/serverDb';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  try {
    const { token, tenant, db } = signedIn(req);

    if (req.method === 'GET') {
      // Get all active global rules
      const { data, error } = await db
        .from('supply_chain.godmode_global_rules')
        .select('id, rule_name, rule_type, rule_value, priority, is_active, created_at')
        .eq('tenant_id', tenant.id)
        .eq('is_active', true)
        .order('priority', { ascending: false });

      if (error) throw new RouteError(error.message);
      return res.status(200).json(data || []);
    }

    if (req.method === 'POST') {
      const { rule_name, rule_type, rule_value, priority = 100 } = req.body;

      if (!rule_name || !rule_type) throw new RouteError('rule_name and rule_type required');

      // Call RPC function to set global rule
      const { data, error } = await db.rpc('godmode_set_global_rule', {
        p_rule_name: rule_name,
        p_rule_type: rule_type,
        p_rule_value: rule_value,
        p_priority: priority
      });

      if (error) throw new RouteError(error.message);
      if (!data?.success) throw new RouteError(data?.error || 'Failed to set rule');

      return res.status(200).json(data);
    }

    return res.status(405).json({ error: 'Use GET or POST' });
  } catch (err: any) {
    return res.status(err.status || 500).json({ error: err.message });
  }
}
