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
      const { data: replies, error } = await supabase
        .from('discuss.thread_replies')
        .select('*')
        .eq('thread_id', id)
        .eq('tenant_id', tenantId)
        .is('deleted_at', null)
        .order('created_at', { ascending: true });

      if (error) throw error;

      // Enrich with author info
      const enriched = await Promise.all(
        replies.map(async (reply) => {
          const { data: user } = await supabase
            .from('auth.users')
            .select('email')
            .eq('id', reply.user_id)
            .single();

          return {
            ...reply,
            author: user?.email || 'Unknown',
          };
        })
      );

      return res.status(200).json(enriched);
    }

    if (method === 'POST') {
      const { body, attachments = [] } = req.body;

      if (!body?.trim()) {
        return res.status(400).json({ error: 'Reply body is required' });
      }

      // Get thread info
      const { data: thread } = await supabase
        .from('discuss.threads')
        .select('channel_id')
        .eq('id', id)
        .eq('tenant_id', tenantId)
        .single();

      if (!thread) {
        return res.status(404).json({ error: 'Thread not found' });
      }

      // Extract mentions
      const mentionRegex = /@\[([^\]]+)\]\(([a-f0-9-]+)\)/g;
      const mentions: string[] = [];
      let match;
      while ((match = mentionRegex.exec(body)) !== null) {
        mentions.push(match[2]);
      }

      const { data: reply, error } = await supabase
        .from('discuss.thread_replies')
        .insert({
          tenant_id: tenantId,
          thread_id: parseInt(id as string),
          channel_id: thread.channel_id,
          user_id: userId,
          kind: 'text',
          body: body.trim(),
          mentions,
          attachments,
        })
        .select()
        .single();

      if (error) throw error;

      // Update thread reply count and timestamp
      await supabase
        .from('discuss.threads')
        .update({
          reply_count: supabase.rpc('increment', { x: 1 }),
          last_reply_at: new Date().toISOString(),
        })
        .eq('id', id);

      return res.status(201).json(reply);
    }

    return res.status(405).json({ error: 'Method not allowed' });
  } catch (error: any) {
    console.error('Thread replies API error:', error);
    return res.status(500).json({ error: error.message });
  }
}
