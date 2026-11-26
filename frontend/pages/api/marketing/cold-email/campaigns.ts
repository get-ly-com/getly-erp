/**
 * Cold Email Campaigns API
 * GET /api/marketing/cold-email/campaigns - List campaigns
 * POST /api/marketing/cold-email/campaigns - Create campaign
 */

import { supabase } from '@/lib/supabase';
import { createClient } from '@supabase/supabase-js';
import type { NextApiRequest, NextApiResponse } from 'next';

const admin = createClient(process.env.SUPABASE_URL!, process.env.SUPABASE_SERVICE_ROLE_KEY!);

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method === 'GET') {
    return handleGet(req, res);
  } else if (req.method === 'POST') {
    return handlePost(req, res);
  }
  res.status(405).json({ error: 'Method not allowed' });
}

async function handleGet(req: NextApiRequest, res: NextApiResponse) {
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

    // Get campaigns
    const { data: campaigns, error: campaignsError } = await admin
      .from('marketing.cold_email_campaigns')
      .select(`
        *,
        sequences:marketing.cold_email_sequences (
          id,
          sequence_name,
          total_steps,
          steps:marketing.cold_email_steps (count)
        )
      `)
      .eq('tenant_id', profile.tenant_id)
      .order('created_at', { ascending: false });

    if (campaignsError) throw campaignsError;
    res.status(200).json(campaigns);
  } catch (err) {
    console.error('Error:', err);
    res.status(500).json({ error: 'Internal server error' });
  }
}

async function handlePost(req: NextApiRequest, res: NextApiResponse) {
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

    const { name, trade_code, trade_name, sequence_type = 'standard' } = req.body;

    if (!name || !trade_code) {
      return res.status(400).json({ error: 'Missing required fields' });
    }

    // 1. Create campaign
    const { data: campaign, error: campaignError } = await admin
      .from('marketing.cold_email_campaigns')
      .insert({
        tenant_id: profile.tenant_id,
        name,
        trade_code,
        trade_name,
        status: 'draft',
        created_by: user.id,
      })
      .select()
      .single();

    if (campaignError) throw campaignError;

    // 2. Load templates for trade
    const { data: templates, error: templatesError } = await admin.rpc(
      'marketing.get_cold_email_templates_for_trade',
      { p_trade_code: trade_code, p_sequence_type: sequence_type }
    );

    if (templatesError) throw templatesError;

    if (templates && templates.length > 0) {
      // 3. Create sequence
      const { data: sequence, error: sequenceError } = await admin
        .from('marketing.cold_email_sequences')
        .insert({
          campaign_id: campaign.id,
          sequence_name: `${trade_name} - ${sequence_type}`,
          sequence_type,
          total_steps: templates.length,
        })
        .select()
        .single();

      if (sequenceError) throw sequenceError;

      // 4. Create steps
      const steps = templates.map((t: any) => ({
        sequence_id: sequence.id,
        step_number: t.step_number,
        delay_days: t.delay_days,
        subject_line: t.subject_line,
        preview_text: t.preview_text,
        body: t.body,
        cta_text: t.cta_text,
        cta_url: '',
        personalization_tokens: t.personalization_tokens,
      }));

      const { error: stepsError } = await admin
        .from('marketing.cold_email_steps')
        .insert(steps);

      if (stepsError) throw stepsError;
    }

    res.status(201).json({ ...campaign, sequences: [] });
  } catch (err) {
    console.error('Error:', err);
    res.status(500).json({ error: 'Internal server error' });
  }
}
