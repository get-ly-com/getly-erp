/**
 * API: Connect and authenticate with Mailchimp
 */
import { NextApiRequest, NextApiResponse } from 'next';
import { supabase } from '@/lib/supabase';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') {
    return res.status(405).json({ error: 'Method not allowed' });
  }

  const { apiKey, apiServer, tenantId } = req.body;

  if (!apiKey || !apiServer || !tenantId) {
    return res.status(400).json({ error: 'Missing required fields' });
  }

  try {
    // Validate Mailchimp credentials by fetching user info
    const response = await fetch('https://' + apiServer + '.api.mailchimp.com/3.0/lists?count=1', {
      method: 'GET',
      headers: {
        'Authorization': `Bearer ${apiKey}`,
        'Content-Type': 'application/json',
      },
    });

    if (!response.ok) {
      return res.status(401).json({ error: 'Invalid Mailchimp credentials' });
    }

    // Store Mailchimp connection in database
    const { error: insertError } = await supabase
      .from('marketing.mailchimp_connections')
      .insert([
        {
          tenant_id: tenantId,
          api_key: apiKey, // Note: In production, encrypt this
          api_server: apiServer,
          is_active: true,
          connected_at: new Date().toISOString(),
        },
      ]);

    if (insertError) throw insertError;

    return res.status(200).json({
      success: true,
      message: 'Mailchimp connected successfully',
    });
  } catch (error) {
    console.error('Mailchimp connection error:', error);
    return res.status(500).json({ error: 'Failed to connect Mailchimp' });
  }
}
