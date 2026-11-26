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

    if (method === 'POST') {
      const { seconds = 3 } = req.body;

      // Delete existing typing indicator
      await supabase
        .from('discuss.typing_indicators')
        .delete()
        .eq('user_id', userId)
        .eq('channel_id', id);

      // Create new one
      const expiresAt = new Date(Date.now() + seconds * 1000).toISOString();

      const { data: indicator, error } = await supabase
        .from('discuss.typing_indicators')
        .insert({
          tenant_id: tenantId,
          channel_id: id,
          user_id: userId,
          expires_at: expiresAt,
        })
        .select()
        .single();

      if (error) throw error;

      return res.status(201).json({ success: true });
    }

    if (method === 'GET') {
      // Get active typists
      const { data: typists, error } = await supabase
        .from('discuss.typing_indicators')
        .select('user_id')
        .eq('channel_id', id)
        .eq('tenant_id', tenantId)
        .gt('expires_at', new Date().toISOString());

      if (error) throw error;

      // Get user emails
      const enriched = await Promise.all(
        typists.map(async (t: any) => {
          const { data: user } = await supabase
            .from('auth.users')
            .select('email')
            .eq('id', t.user_id)
            .single();

          return {
            user_id: t.user_id,
            email: user?.email,
          };
        })
      );

      return res.status(200).json(enriched);
    }

    return res.status(405).json({ error: 'Method not allowed' });
  } catch (error: any) {
    console.error('Typing indicator API error:', error);
    return res.status(500).json({ error: error.message });
  }
}
