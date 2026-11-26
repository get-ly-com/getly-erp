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
      // Get all DM channels for user
      const { data: dms, error } = await supabase
        .from('discuss.channels')
        .select(`
          *,
          members:discuss.members(user_id)
        `)
        .eq('tenant_id', tenantId)
        .eq('kind', 'dm')
        .order('last_message_at', { ascending: false });

      if (error) throw error;

      // Filter to only DMs user is part of
      const userDms = dms.filter((dm: any) =>
        dm.members.some((m: any) => m.user_id === userId)
      );

      return res.status(200).json(userDms);
    }

    if (method === 'POST') {
      const { user_id: otherUserId } = req.body;

      if (!otherUserId) {
        return res.status(400).json({ error: 'User ID is required' });
      }

      if (otherUserId === userId) {
        return res.status(400).json({ error: 'Cannot DM yourself' });
      }

      // Create or get DM channel
      const dmKey = [userId, otherUserId].sort().join(',');

      let { data: dm, error: selectError } = await supabase
        .from('discuss.channels')
        .select('*')
        .eq('tenant_id', tenantId)
        .eq('kind', 'dm')
        .eq('dm_key', dmKey)
        .single();

      if (selectError && selectError.code === 'PGRST116') {
        // Not found, create new DM
        const { data: newDm, error: insertError } = await supabase
          .from('discuss.channels')
          .insert({
            tenant_id: tenantId,
            kind: 'dm',
            dm_key: dmKey,
            is_private: true,
            created_by: userId,
            name: `DM ${otherUserId.substring(0, 8)}`,
          })
          .select()
          .single();

        if (insertError) throw insertError;

        dm = newDm;

        // Add both users as members
        await supabase.from('discuss.members').insert([
          { channel_id: dm.id, tenant_id: tenantId, user_id: userId },
          { channel_id: dm.id, tenant_id: tenantId, user_id: otherUserId },
        ]);
      } else if (selectError) {
        throw selectError;
      }

      return res.status(200).json(dm);
    }

    return res.status(405).json({ error: 'Method not allowed' });
  } catch (error: any) {
    console.error('DMs API error:', error);
    return res.status(500).json({ error: error.message });
  }
}
