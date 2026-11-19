import { createClient } from '@supabase/supabase-js';
import { NextApiRequest, NextApiResponse } from 'next';

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL || '',
  process.env.SUPABASE_SERVICE_ROLE_KEY || ''
);

export function validatePhoneNumber(phone: string): boolean {
  const cleaned = phone.replace(/\D/g, '');
  return cleaned.length >= 10 && cleaned.length <= 15;
}

export function formatPhoneNumber(phone: string): string {
  return phone.replace(/\D/g, '');
}

export async function getTenantIdFromRequest(req: NextApiRequest): Promise<string | null> {
  const authHeader = req.headers.authorization;
  if (!authHeader?.startsWith('Bearer ')) return null;

  const token = authHeader.slice(7);
  const { data } = await supabase.auth.getUser(token);

  if (!data.user) return null;

  // user_metadata can be edited by the user, so the company comes from membership only
  const asked = typeof req.headers['x-tenant-id'] === 'string' ? req.headers['x-tenant-id'] : '';
  let query = supabase.from('tenant_members').select('tenant_id').eq('user_id', data.user.id);
  if (asked) query = query.eq('tenant_id', asked);
  const { data: member } = await query.limit(1).maybeSingle();
  return member?.tenant_id || null;
}

export async function verifyApiKey(key: string): Promise<{ tenant_id: string; rate_limit: number } | null> {
  const { data, error } = await supabase
    .from('engagement.api_keys')
    .select('tenant_id, rate_limit, is_active')
    .eq('key_hash', hashApiKey(key))
    .eq('is_active', true)
    .single();

  if (error || !data) return null;
  return { tenant_id: data.tenant_id, rate_limit: data.rate_limit };
}

export function hashApiKey(key: string): string {
  const crypto = require('crypto');
  return crypto.createHash('sha256').update(key).digest('hex');
}

export function generateApiKey(): string {
  const crypto = require('crypto');
  return 'eg_' + crypto.randomBytes(24).toString('hex');
}

export async function recordMessage(
  tenantId: string,
  contactId: string,
  campaignId: string,
  content: string,
  channel: string,
  status: string = 'pending'
) {
  return supabase.from('engagement.messages').insert({
    tenant_id: tenantId,
    contact_id: contactId,
    campaign_id: campaignId,
    content,
    channel,
    status,
    created_at: new Date().toISOString(),
  });
}

export async function attributeOrderToCampaign(
  tenantId: string,
  contactPhone: string,
  externalOrderId: string
) {
  const { data: contact } = await supabase
    .from('engagement.contacts')
    .select('id')
    .eq('tenant_id', tenantId)
    .eq('phone', formatPhoneNumber(contactPhone))
    .single();

  if (!contact) return null;

  const { data: message } = await supabase
    .from('engagement.messages')
    .select('campaign_id')
    .eq('contact_id', contact.id)
    .eq('status', 'delivered')
    .gte('created_at', new Date(Date.now() - 7 * 24 * 60 * 60 * 1000).toISOString())
    .order('created_at', { ascending: false })
    .limit(1)
    .single();

  if (!message) return null;

  return supabase
    .from('engagement.orders')
    .update({ campaign_id: message.campaign_id })
    .eq('external_id', externalOrderId)
    .eq('tenant_id', tenantId);
}

export async function calculateCampaignCost(
  tenantId: string,
  campaignId: string
): Promise<number> {
  const { data: contacts, error } = await supabase
    .from('engagement.messages')
    .select('id')
    .eq('campaign_id', campaignId)
    .eq('status', 'delivered');

  if (error || !contacts) return 0;

  const { data: settings } = await supabase
    .from('engagement.settings')
    .select('marketing_message_rate')
    .eq('tenant_id', tenantId)
    .single();

  return (contacts.length || 0) * (settings?.marketing_message_rate || 0.01);
}

export function respondWithError(res: NextApiResponse, status: number, message: string) {
  return res.status(status).json({ error: message });
}

export function respondWithSuccess(res: NextApiResponse, data: any) {
  return res.status(200).json(data);
}
