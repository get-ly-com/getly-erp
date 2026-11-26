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

    if (method === 'PUT') {
      const { status, message: statusMessage } = req.body;

      const validStatuses = ['active', 'idle', 'away', 'do_not_disturb'];
      if (!validStatuses.includes(status)) {
        return res.status(400).json({ error: 'Invalid status' });
      }

      const { data: presence, error } = await supabase
        .from('discuss.user_presence')
        .upsert(
          {
            user_id: userId,
            tenant_id: tenantId,
            status,
            status_message: statusMessage || null,
            last_seen_at: new Date().toISOString(),
            updated_at: new Date().toISOString(),
          },
          { onConflict: 'user_id' }
        )
        .select()
        .single();

      if (error) throw error;

      return res.status(200).json(presence);
    }

    if (method === 'GET') {
      const { channel_id } = req.query;

      if (!channel_id) {
        return res.status(400).json({ error: 'Channel ID is required' });
      }

      // Get all members of channel
      const { data: members, error: membersError } = await supabase
        .from('discuss.members')
        .select('user_id')
        .eq('channel_id', channel_id);

      if (membersError) throw membersError;

      // Get presence for these members
      const memberIds = members.map((m: any) => m.user_id);

      const { data: presences, error } = await supabase
        .from('discuss.user_presence')
        .select('*')
        .eq('tenant_id', tenantId)
        .in('user_id', memberIds)
        .gt('last_seen_at', new Date(Date.now() - 5 * 60 * 1000).toISOString());

      if (error) throw error;

      // Enrich with user emails
      const enriched = await Promise.all(
        presences.map(async (presence: any) => {
          const { data: user } = await supabase
            .from('auth.users')
            .select('email')
            .eq('id', presence.user_id)
            .single();

          return {
            ...presence,
            email: user?.email,
          };
        })
      );

      return res.status(200).json(enriched);
    }

    return res.status(405).json({ error: 'Method not allowed' });
  } catch (error: any) {
    console.error('Presence API error:', error);
    return res.status(500).json({ error: error.message });
  }
}
