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
      const { limit = '50', offset = '0' } = req.query;

      // Verify user is member of channel
      const { data: member } = await supabase
        .from('discuss.members')
        .select('*')
        .eq('channel_id', id)
        .eq('user_id', userId)
        .single();

      if (!member) {
        return res.status(403).json({ error: 'Not a member of this channel' });
      }

      const { data: messages, error } = await supabase
        .from('discuss.messages')
        .select(`
          *,
          reactions:discuss.reactions(emoji, count)
        `)
        .eq('channel_id', id)
        .eq('tenant_id', tenantId)
        .is('deleted_at', null)
        .order('created_at', { ascending: false })
        .range(parseInt(offset as string), parseInt(offset as string) + parseInt(limit as string) - 1);

      if (error) throw error;

      // Enrich with author info
      const enriched = await Promise.all(
        messages.map(async (msg) => {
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

    if (method === 'POST') {
      const { body, attachments = [] } = req.body;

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

      const { data: message, error } = await supabase
        .from('discuss.messages')
        .insert({
          tenant_id: tenantId,
          channel_id: id,
          user_id: userId,
          kind: 'text',
          body: body.trim(),
          mentions,
          attachments,
        })
        .select()
        .single();

      if (error) throw error;

      return res.status(201).json(message);
    }

    return res.status(405).json({ error: 'Method not allowed' });
  } catch (error: any) {
    console.error('Messages API error:', error);
    return res.status(500).json({ error: error.message });
  }
}
