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
      // Get all channels for user
      const { data: channels, error } = await supabase
        .from('discuss.channels')
        .select('*')
        .eq('tenant_id', tenantId)
        .order('created_at', { ascending: false });

      if (error) throw error;

      // Get unread counts and last message info
      const enriched = await Promise.all(
        channels.map(async (channel) => {
          const { data: lastMsg } = await supabase
            .from('discuss.messages')
            .select('created_at')
            .eq('channel_id', channel.id)
            .order('created_at', { ascending: false })
            .limit(1)
            .single();

          const { count: unreadCount } = await supabase
            .from('discuss.messages')
            .select('*', { count: 'exact', head: true })
            .eq('channel_id', channel.id)
            .gt('created_at', channel.last_read_at || '1970-01-01');

          return {
            ...channel,
            last_message_at: lastMsg?.created_at,
            unread_count: unreadCount || 0,
          };
        })
      );

      return res.status(200).json(enriched);
    }

    if (method === 'POST') {
      const { name, description, is_private } = req.body;

      const { data: channel, error } = await supabase
        .from('discuss.channels')
        .insert({
          tenant_id: tenantId,
          name,
          description: description || '',
          kind: is_private ? 'private' : 'public',
          created_by: userId,
        })
        .select()
        .single();

      if (error) throw error;

      // Add creator as member
      await supabase.from('discuss.members').insert({
        channel_id: channel.id,
        tenant_id: tenantId,
        user_id: userId,
      });

      return res.status(201).json(channel);
    }

    return res.status(405).json({ error: 'Method not allowed' });
  } catch (error: any) {
    console.error('Chat API error:', error);
    return res.status(500).json({ error: error.message });
  }
}
