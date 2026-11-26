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
      const { data: starred, error } = await supabase
        .from('discuss.starred_messages')
        .insert({
          tenant_id: tenantId,
          user_id: userId,
          message_id: parseInt(id as string),
        })
        .select()
        .single();

      if (error && error.code === '23505') {
        return res.status(400).json({ error: 'Already starred' });
      }

      if (error) throw error;

      return res.status(201).json(starred);
    }

    if (method === 'DELETE') {
      const { error } = await supabase
        .from('discuss.starred_messages')
        .delete()
        .eq('message_id', parseInt(id as string))
        .eq('user_id', userId);

      if (error) throw error;

      return res.status(204).end();
    }

    return res.status(405).json({ error: 'Method not allowed' });
  } catch (error: any) {
    console.error('Star message API error:', error);
    return res.status(500).json({ error: error.message });
  }
}
