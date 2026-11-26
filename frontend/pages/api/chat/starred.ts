import type { NextApiRequest, NextApiResponse } from 'next';
import { createClient } from '@supabase/supabase-js';

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_ROLE_KEY!
);

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  try {
    const { method } = req;
    const tenantId = req.headers['x-tenant-id'] as string;
    const userId = req.headers['x-user-id'] as string;

    if (!tenantId || !userId) {
      return res.status(401).json({ error: 'Unauthorized' });
    }

    if (method === 'GET') {
      const { data: starred, error } = await supabase
        .from('discuss.starred_messages')
        .select(`
          message_id,
          message:discuss.messages(*)
        `)
        .eq('user_id', userId)
        .eq('tenant_id', tenantId)
        .order('starred_at', { ascending: false });

      if (error) throw error;

      // Enrich with author info
      const enriched = await Promise.all(
        starred.map(async (item: any) => {
          const { data: user } = await supabase
            .from('auth.users')
            .select('email')
            .eq('id', item.message.user_id)
            .single();

          return {
            ...item.message,
            author: user?.email || 'Unknown',
          };
        })
      );

      return res.status(200).json(enriched);
    }

    return res.status(405).json({ error: 'Method not allowed' });
  } catch (error: any) {
    console.error('Starred messages API error:', error);
    return res.status(500).json({ error: error.message });
  }
}
