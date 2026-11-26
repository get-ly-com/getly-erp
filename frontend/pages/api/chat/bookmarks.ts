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
      const { folder = 'default' } = req.query;

      const { data: bookmarks, error } = await supabase
        .from('discuss.message_bookmarks')
        .select(`
          *,
          message:discuss.messages(*)
        `)
        .eq('user_id', userId)
        .eq('tenant_id', tenantId)
        .eq('folder', folder)
        .order('bookmarked_at', { ascending: false });

      if (error) throw error;

      // Enrich with author info
      const enriched = await Promise.all(
        bookmarks.map(async (item: any) => {
          const { data: user } = await supabase
            .from('auth.users')
            .select('email')
            .eq('id', item.message.user_id)
            .single();

          return {
            ...item.message,
            author: user?.email || 'Unknown',
            bookmark_note: item.note,
            bookmarked_at: item.bookmarked_at,
          };
        })
      );

      return res.status(200).json(enriched);
    }

    if (method === 'POST') {
      const { message_id, folder = 'default', note } = req.body;

      if (!message_id) {
        return res.status(400).json({ error: 'Message ID is required' });
      }

      const { data: bookmark, error } = await supabase
        .from('discuss.message_bookmarks')
        .upsert(
          {
            tenant_id: tenantId,
            user_id: userId,
            message_id: parseInt(message_id),
            folder,
            note: note || null,
          },
          { onConflict: 'user_id,message_id' }
        )
        .select()
        .single();

      if (error) throw error;

      return res.status(201).json(bookmark);
    }

    if (method === 'DELETE') {
      const { message_id } = req.body;

      if (!message_id) {
        return res.status(400).json({ error: 'Message ID is required' });
      }

      const { error } = await supabase
        .from('discuss.message_bookmarks')
        .delete()
        .eq('message_id', parseInt(message_id))
        .eq('user_id', userId);

      if (error) throw error;

      return res.status(204).end();
    }

    return res.status(405).json({ error: 'Method not allowed' });
  } catch (error: any) {
    console.error('Bookmarks API error:', error);
    return res.status(500).json({ error: error.message });
  }
}
