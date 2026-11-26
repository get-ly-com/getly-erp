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

    // Get message
    const { data: message, error: msgError } = await supabase
      .from('discuss.messages')
      .select('*')
      .eq('id', id)
      .eq('tenant_id', tenantId)
      .single();

    if (msgError || !message) {
      return res.status(404).json({ error: 'Message not found' });
    }

    // Check authorization (only owner can edit/delete)
    if (message.user_id !== userId) {
      return res.status(403).json({ error: 'Not authorized' });
    }

    if (method === 'PUT') {
      const { body } = req.body;

      if (!body?.trim()) {
        return res.status(400).json({ error: 'Message body is required' });
      }

      // Extract mentions
      const mentionRegex = /@\[([^\]]+)\]\(([a-f0-9-]+)\)/g;
      const mentions: string[] = [];
      let match;
      while ((match = mentionRegex.exec(body)) !== null) {
        mentions.push(match[2]);
      }

      const { data: updated, error } = await supabase
        .from('discuss.messages')
        .update({
          body: body.trim(),
          mentions,
          edited_at: new Date().toISOString(),
        })
        .eq('id', id)
        .select()
        .single();

      if (error) throw error;

      return res.status(200).json(updated);
    }

    if (method === 'DELETE') {
      const { data: deleted, error } = await supabase
        .from('discuss.messages')
        .update({ deleted_at: new Date().toISOString() })
        .eq('id', id)
        .select()
        .single();

      if (error) throw error;

      return res.status(200).json({ success: true });
    }

    return res.status(405).json({ error: 'Method not allowed' });
  } catch (error: any) {
    console.error('Message API error:', error);
    return res.status(500).json({ error: error.message });
  }
}
