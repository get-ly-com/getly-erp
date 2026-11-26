import type { NextApiRequest, NextApiResponse } from 'next';
import { createClient } from '@supabase/supabase-js';

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_ROLE_KEY!
);

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  try {
    const { id } = req.query;
    const { method } = req;
    const tenantId = req.headers['x-tenant-id'] as string;
    const userId = req.headers['x-user-id'] as string;

    if (!tenantId || !userId) {
      return res.status(401).json({ error: 'Unauthorized' });
    }

    if (method === 'GET') {
      const { data: pinned, error } = await supabase
        .from('discuss.pinned_messages')
        .select(`
          *,
          message:discuss.messages(body, created_at, user_id)
        `)
        .eq('channel_id', id)
        .eq('tenant_id', tenantId)
        .order('pinned_at', { ascending: false });

      if (error) throw error;

      // Enrich with author and pinner info
      const enriched = await Promise.all(
        pinned.map(async (pin: any) => {
          const { data: author } = await supabase
            .from('auth.users')
            .select('email')
            .eq('id', pin.message.user_id)
            .single();

          const { data: pinner } = await supabase
            .from('auth.users')
            .select('email')
            .eq('id', pin.pinned_by)
            .single();

          return {
            ...pin,
            author: author?.email || 'Unknown',
            pinned_by_email: pinner?.email || 'Unknown',
          };
        })
      );

      return res.status(200).json(enriched);
    }

    return res.status(405).json({ error: 'Method not allowed' });
  } catch (error: any) {
    console.error('Pinned messages API error:', error);
    return res.status(500).json({ error: error.message });
  }
}
