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

    // Verify message exists
    const { data: message, error: msgError } = await supabase
      .from('discuss.messages')
      .select('*')
      .eq('id', id)
      .eq('tenant_id', tenantId)
      .single();

    if (msgError || !message) {
      return res.status(404).json({ error: 'Message not found' });
    }

    if (method === 'POST') {
      const { emoji } = req.body;

      if (!emoji) {
        return res.status(400).json({ error: 'Emoji is required' });
      }

      // Check if user already reacted with this emoji
      const { data: existing } = await supabase
        .from('discuss.reactions')
        .select('*')
        .eq('message_id', parseInt(id as string))
        .eq('user_id', userId)
        .eq('emoji', emoji)
        .single();

      if (existing) {
        return res.status(400).json({ error: 'Already reacted with this emoji' });
      }

      const { data: reaction, error } = await supabase
        .from('discuss.reactions')
        .insert({
          tenant_id: tenantId,
          message_id: parseInt(id as string),
          user_id: userId,
          emoji,
        })
        .select()
        .single();

      if (error) throw error;

      return res.status(201).json(reaction);
    }

    if (method === 'DELETE') {
      const { emoji } = req.query;

      const { error } = await supabase
        .from('discuss.reactions')
        .delete()
        .eq('message_id', parseInt(id as string))
        .eq('user_id', userId)
        .eq('emoji', emoji);

      if (error) throw error;

      return res.status(204).end();
    }

    return res.status(405).json({ error: 'Method not allowed' });
  } catch (error: any) {
    console.error('Reactions API error:', error);
    return res.status(500).json({ error: error.message });
  }
}
