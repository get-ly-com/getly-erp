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
      const { data: apps, error } = await supabase
        .from('discuss.apps')
        .select(`
          *,
          slash_commands:discuss.slash_commands(*)
        `)
        .eq('tenant_id', tenantId)
        .eq('enabled', true)
        .order('installed_at', { ascending: false });

      if (error) throw error;

      return res.status(200).json(apps);
    }

    if (method === 'POST') {
      const { app_id } = req.body;

      const { data: app, error: fetchError } = await supabase
        .from('discuss.apps')
        .select('*')
        .eq('id', app_id)
        .single();

      if (fetchError || !app) {
        return res.status(404).json({ error: 'App not found' });
      }

      // Check if already installed
      const { data: existing } = await supabase
        .from('discuss.apps')
        .select('*')
        .eq('tenant_id', tenantId)
        .eq('id', app_id)
        .single();

      if (existing) {
        return res.status(400).json({ error: 'App already installed' });
      }

      const { data: installed, error } = await supabase
        .from('discuss.apps')
        .insert({
          tenant_id: tenantId,
          name: app.name,
          description: app.description,
          icon_url: app.icon_url,
          verified: app.verified,
          api_url: app.api_url,
          api_key: `key_${Date.now()}_${Math.random().toString(36).substr(2, 9)}`,
          webhook_url: app.webhook_url,
          installed_by: userId,
        })
        .select()
        .single();

      if (error) throw error;

      return res.status(201).json(installed);
    }

    return res.status(405).json({ error: 'Method not allowed' });
  } catch (error: any) {
    console.error('Apps API error:', error);
    return res.status(500).json({ error: error.message });
  }
}
