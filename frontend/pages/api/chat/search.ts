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
      const { q, channel, from, since, until, has_attachments } = req.query;

      let query = supabase
        .from('discuss.messages')
        .select(`
          *,
          channel:discuss.channels(name, kind)
        `)
        .eq('tenant_id', tenantId)
        .is('deleted_at', null)
        .order('created_at', { ascending: false })
        .limit(100);

      // Add search query
      if (q) {
        query = query.ilike('body', `%${q}%`);
      }

      // Filter by channel
      if (channel) {
        query = query.eq('channel_id', channel);
      }

      // Filter by user
      if (from) {
        query = query.eq('user_id', from);
      }

      // Date range filters
      if (since) {
        query = query.gte('created_at', `${since}T00:00:00Z`);
      }

      if (until) {
        query = query.lte('created_at', `${until}T23:59:59Z`);
      }

      // Filter by attachments
      if (has_attachments === 'true') {
        query = query.gt('attachments->length', 0);
      }

      const { data: messages, error } = await query;

      if (error) throw error;

      // Enrich with author info
      const enriched = await Promise.all(
        messages.map(async (msg: any) => {
          const { data: user } = await supabase
            .from('auth.users')
            .select('email')
            .eq('id', msg.user_id)
            .single();

          return {
            ...msg,
            author: user?.email || 'Unknown',
          };
        })
      );

      return res.status(200).json(enriched);
    }

    return res.status(405).json({ error: 'Method not allowed' });
  } catch (error: any) {
    console.error('Search API error:', error);
    return res.status(500).json({ error: error.message });
  }
}
