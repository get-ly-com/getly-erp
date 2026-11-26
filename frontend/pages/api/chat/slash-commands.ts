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
      const { data: commands, error } = await supabase
        .from('discuss.slash_commands')
        .select(`
          *,
          app:discuss.apps(name, icon_url)
        `)
        .eq('tenant_id', tenantId)
        .eq('enabled', true)
        .order('usage_count', { ascending: false });

      if (error) throw error;

      return res.status(200).json(commands);
    }

    if (method === 'POST') {
      const { command, channel_id, args } = req.body;

      if (!command || !command.startsWith('/')) {
        return res.status(400).json({ error: 'Invalid command format' });
      }

      // Find command definition
      const { data: cmdDef } = await supabase
        .from('discuss.slash_commands')
        .select(`
          *,
          app:discuss.apps(api_url, api_key)
        `)
        .eq('tenant_id', tenantId)
        .eq('command', command.substring(1))
        .eq('enabled', true)
        .single();

      if (!cmdDef) {
        return res.status(404).json({ error: 'Command not found' });
      }

      // Execute command via app API
      try {
        const response = await fetch(cmdDef.app.api_url, {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            'Authorization': `Bearer ${cmdDef.app.api_key}`,
          },
          body: JSON.stringify({
            command,
            channel_id,
            args,
            user_id: userId,
            tenant_id: tenantId,
          }),
        });

        if (!response.ok) {
          throw new Error(`App API error: ${response.status}`);
        }

        const result = await response.json();

        // Increment usage count
        await supabase
          .from('discuss.slash_commands')
          .update({ usage_count: (cmdDef.usage_count || 0) + 1 })
          .eq('id', cmdDef.id);

        return res.status(200).json(result);
      } catch (apiError: any) {
        return res.status(500).json({
          error: `Command execution failed: ${apiError.message}`,
        });
      }
    }

    return res.status(405).json({ error: 'Method not allowed' });
  } catch (error: any) {
    console.error('Slash commands API error:', error);
    return res.status(500).json({ error: error.message });
  }
}
