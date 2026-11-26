/**
 * API: Sync cold email campaign to Mailchimp
 */
import { NextApiRequest, NextApiResponse } from 'next';
import { supabase } from '@/lib/supabase';
import { MailchimpService } from '@/lib/mailchimp-service';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') {
    return res.status(405).json({ error: 'Method not allowed' });
  }

  const { campaignId, tenantId, stepNumber } = req.body;

  if (!campaignId || !tenantId || stepNumber === undefined) {
    return res.status(400).json({ error: 'Missing required fields' });
  }

  try {
    // Get Mailchimp connection
    const { data: connection } = await supabase
      .from('marketing.mailchimp_connections')
      .select('api_key, api_server')
      .eq('tenant_id', tenantId)
      .eq('is_active', true)
      .single();

    if (!connection) {
      return res.status(400).json({ error: 'Mailchimp not connected' });
    }

    // Get campaign details
    const { data: campaign } = await supabase
      .from('marketing.cold_email_campaigns')
      .select('*')
      .eq('id', campaignId)
      .single();

    if (!campaign) {
      return res.status(404).json({ error: 'Campaign not found' });
    }

    // Get email step
    const { data: steps } = await supabase
      .from('marketing.cold_email_steps')
      .select('*')
      .eq('sequence_id', (await supabase
        .from('marketing.cold_email_sequences')
        .select('id')
        .eq('campaign_id', campaignId)
        .single()
      ).data?.id)
      .eq('step_number', stepNumber);

    if (!steps || steps.length === 0) {
      return res.status(404).json({ error: 'Email step not found' });
    }

    const step = steps[0];

    // Initialize Mailchimp service
    const mailchimp = new MailchimpService({
      apiKey: connection.api_key,
      apiServer: connection.api_server,
      dataCenter: connection.api_server,
    });

    // Get or create audience for this trade
    const audiences = await mailchimp.getAudiences();
    let audienceId = audiences.find(a => a.name === `${campaign.trade_name} - Cold Email`)?.id;

    if (!audienceId) {
      const newAudience = await mailchimp.createAudience(
        `${campaign.trade_name} - Cold Email`,
        'campaigns@get-ly.com'
      );
      audienceId = newAudience.id;
    }

    // Get recipients for this campaign
    const { data: recipients } = await supabase
      .from('marketing.cold_email_recipients')
      .select('email, first_name, company_name')
      .eq('campaign_id', campaignId);

    if (recipients && recipients.length > 0) {
      // Add recipients to Mailchimp audience
      await mailchimp.addRecipients(
        audienceId,
        recipients.map(r => ({
          email_address: r.email,
          status: 'pending',
          merge_fields: {
            FNAME: r.first_name,
            COMPANY: r.company_name,
          },
          tags: [campaign.trade_name, `Step ${stepNumber}`],
        }))
      );
    }

    // Create Mailchimp campaign
    const mcCampaign = await mailchimp.createCampaign(
      audienceId,
      `${campaign.name} - Step ${stepNumber}`,
      step.subject_line,
      step.preview_text,
      step.body
    );

    // Store Mailchimp campaign mapping
    await supabase
      .from('marketing.mailchimp_campaign_mappings')
      .insert([
        {
          tenant_id: tenantId,
          cold_email_campaign_id: campaignId,
          cold_email_step_number: stepNumber,
          mailchimp_campaign_id: mcCampaign.id,
          mailchimp_list_id: audienceId,
          synced_at: new Date().toISOString(),
        },
      ]);

    return res.status(200).json({
      success: true,
      mailchimpCampaignId: mcCampaign.id,
      message: 'Campaign synced to Mailchimp successfully',
    });
  } catch (error) {
    console.error('Campaign sync error:', error);
    return res.status(500).json({ error: 'Failed to sync campaign' });
  }
}
