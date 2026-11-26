/**
 * Cold Email Recipients API
 * POST /api/marketing/cold-email/recipients
 * Handle CSV uploads and recipient management
 */

import { createClient } from '@supabase/supabase-js';
import type { NextApiRequest, NextApiResponse } from 'next';
import csv from 'csv-parse/sync';

const admin = createClient(process.env.SUPABASE_URL!, process.env.SUPABASE_SERVICE_ROLE_KEY!);

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') {
    return res.status(405).json({ error: 'Method not allowed' });
  }

  try {
    const { authorization } = req.headers;
    if (!authorization) return res.status(401).json({ error: 'Unauthorized' });

    const token = authorization.split(' ')[1];
    const { data: { user }, error: userError } = await admin.auth.getUser(token);
    if (userError || !user) return res.status(401).json({ error: 'Invalid token' });

    // Get user's tenant
    const { data: profile, error: profileError } = await admin
      .from('public.profiles')
      .select('tenant_id')
      .eq('id', user.id)
      .single();

    if (profileError || !profile) return res.status(401).json({ error: 'No tenant found' });

    const { campaignId, recipients } = req.body;

    if (!campaignId || !recipients) {
      return res.status(400).json({ error: 'Missing campaignId or recipients' });
    }

    // Verify campaign belongs to tenant
    const { data: campaign, error: campaignError } = await admin
      .from('marketing.cold_email_campaigns')
      .select('id')
      .eq('id', campaignId)
      .eq('tenant_id', profile.tenant_id)
      .single();

    if (campaignError || !campaign) {
      return res.status(403).json({ error: 'Campaign not found' });
    }

    // Parse recipients CSV format: email, first_name, last_name, company_name, title
    const rows = typeof recipients === 'string'
      ? csv.parse(recipients, { columns: true, skip_empty_lines: true })
      : recipients;

    if (!Array.isArray(rows) || rows.length === 0) {
      return res.status(400).json({ error: 'No recipients found' });
    }

    // Validate and prepare recipient records
    const recipientRecords = rows
      .filter((row: any) => row.email && row.email.includes('@'))
      .map((row: any) => ({
        campaign_id: campaignId,
        email_address: row.email.toLowerCase().trim(),
        first_name: row.first_name || null,
        last_name: row.last_name || null,
        company_name: row.company_name || null,
        title: row.title || null,
        status: 'pending',
        opted_in_at: new Date().toISOString(),
      }));

    if (recipientRecords.length === 0) {
      return res.status(400).json({ error: 'No valid email addresses found' });
    }

    // Insert recipients (upsert to avoid duplicates)
    const { data: inserted, error: insertError } = await admin
      .from('marketing.cold_email_recipients')
      .upsert(recipientRecords, { onConflict: 'campaign_id,email_address' })
      .select();

    if (insertError) throw insertError;

    // Update campaign recipient count
    const { error: updateError } = await admin
      .from('marketing.cold_email_campaigns')
      .update({
        total_recipients: recipientRecords.length,
        updated_at: new Date().toISOString()
      })
      .eq('id', campaignId);

    if (updateError) throw updateError;

    res.status(200).json({
      imported: inserted?.length || 0,
      duplicates: rows.length - (inserted?.length || 0),
    });
  } catch (err) {
    console.error('Error:', err);
    res.status(500).json({ error: 'Internal server error' });
  }
}
