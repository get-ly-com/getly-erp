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

    if (method === 'POST') {
      const { message_id } = req.body;

      // Get the message
      const { data: message, error: msgError } = await supabase
        .from('discuss.messages')
        .select('*')
        .eq('id', message_id)
        .eq('tenant_id', tenantId)
        .single();

      if (msgError || !message) {
        return res.status(404).json({ error: 'Message not found' });
      }

      // Create or get thread
      const { data: thread, error: threadError } = await supabase
        .from('discuss.threads')
        .upsert(
          {
            tenant_id: tenantId,
            channel_id: message.channel_id,
            message_id: message_id,
            created_by: userId,
          },
          { onConflict: 'channel_id,message_id' }
        )
        .select()
        .single();

      if (threadError) throw threadError;

      return res.status(201).json(thread);
    }

    return res.status(405).json({ error: 'Method not allowed' });
  } catch (error: any) {
    console.error('Threads API error:', error);
    return res.status(500).json({ error: error.message });
  }
}
