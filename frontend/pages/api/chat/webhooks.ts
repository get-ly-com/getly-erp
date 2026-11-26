import type { NextApiRequest, NextApiResponse } from 'next';
import { createClient } from '@supabase/supabase-js';
import crypto from 'crypto';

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
      const { channel_id } = req.query;

      if (!channel_id) {
        return res.status(400).json({ error: 'Channel ID is required' });
      }

      const { data: webhooks, error } = await supabase
        .from('discuss.webhooks')
        .select('*')
        .eq('channel_id', channel_id)
        .eq('tenant_id', tenantId);

      if (error) throw error;

      return res.status(200).json(webhooks);
    }

    if (method === 'POST') {
      const { channel_id, url, event_types = ['message.created'] } = req.body;

      if (!channel_id || !url) {
        return res.status(400).json({ error: 'Channel ID and URL are required' });
      }

      // Generate secret
      const secret = crypto.randomBytes(32).toString('hex');

      const { data: webhook, error } = await supabase
        .from('discuss.webhooks')
        .insert({
          tenant_id: tenantId,
          channel_id,
          url,
          event_types,
          secret,
          created_by: userId,
        })
        .select()
        .single();

      if (error) throw error;

      return res.status(201).json(webhook);
    }

    if (method === 'DELETE') {
      const { webhook_id } = req.body;

      if (!webhook_id) {
        return res.status(400).json({ error: 'Webhook ID is required' });
      }

      const { error } = await supabase
        .from('discuss.webhooks')
        .delete()
        .eq('id', webhook_id)
        .eq('tenant_id', tenantId);

      if (error) throw error;

      return res.status(204).end();
    }

    return res.status(405).json({ error: 'Method not allowed' });
  } catch (error: any) {
    console.error('Webhooks API error:', error);
    return res.status(500).json({ error: error.message });
  }
}
