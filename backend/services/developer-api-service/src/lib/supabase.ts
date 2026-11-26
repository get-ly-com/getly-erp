import { createClient } from '@supabase/supabase-js';
import { logger } from './logger';

const supabaseUrl = process.env.SUPABASE_URL;
const supabaseAnonKey = process.env.SUPABASE_ANON_KEY;
const supabaseServiceKey = process.env.SUPABASE_SERVICE_KEY;

if (!supabaseUrl) {
  logger.error('SUPABASE_URL environment variable is not set');
  throw new Error('SUPABASE_URL is required');
}

if (!supabaseServiceKey) {
  logger.error('SUPABASE_SERVICE_KEY environment variable is not set');
  throw new Error('SUPABASE_SERVICE_KEY is required');
}

// Client for public access
export const supabasePublic = createClient(supabaseUrl, supabaseAnonKey || '');

// Client with service role for admin operations
export const supabaseAdmin = createClient(supabaseUrl, supabaseServiceKey);

// Database types
export interface DeveloperAccount {
  id: string;
  email: string;
  company_name: string;
  created_at: string;
  updated_at: string;
}

export interface ApiKey {
  id: string;
  developer_id: string;
  key_hash: string;
  name: string;
  last_used_at: string | null;
  expires_at: string | null;
  is_active: boolean;
  created_at: string;
  revoked_at: string | null;
}

export interface SaasInstance {
  id: string;
  developer_id: string;
  name: string;
  status: 'pending' | 'provisioning' | 'active' | 'failed' | 'suspended' | 'deleted';
  url: string | null;
  subdomain: string;
  plan: 'starter' | 'professional' | 'enterprise';
  environment: 'development' | 'staging' | 'production';
  created_at: string;
  updated_at: string;
  deleted_at: string | null;
  error_message: string | null;
  metadata: Record<string, any>;
}

export interface ApiKeyToken {
  id: string;
  developer_id: string;
  key_hash: string;
  name: string;
  last_used_at: string | null;
  expires_at: string | null;
  is_active: boolean;
  created_at: string;
  revoked_at: string | null;
}

export interface RevenueEntry {
  id: string;
  developer_id: string;
  saas_id: string | null;
  amount: number;
  revenue_share_percentage: number;
  payout_amount: number;
  transaction_type: 'subscription' | 'transaction_fee' | 'api_call';
  status: 'pending' | 'processed' | 'paid';
  period_start: string;
  period_end: string;
  created_at: string;
  processed_at: string | null;
  paid_at: string | null;
}

export interface WebhookEvent {
  id: string;
  event_type: string;
  data: Record<string, any>;
  delivered_at: string | null;
  retry_count: number;
  created_at: string;
}

// Helper functions
export async function getDeveloperById(developerId: string) {
  const { data, error } = await supabaseAdmin
    .from('developer_accounts')
    .select('*')
    .eq('id', developerId)
    .single();

  if (error) {
    logger.error(`Failed to get developer ${developerId}:`, error);
    throw error;
  }

  return data as DeveloperAccount;
}

export async function getDeveloperByEmail(email: string) {
  const { data, error } = await supabaseAdmin
    .from('developer_accounts')
    .select('*')
    .eq('email', email)
    .single();

  if (error) {
    if (error.code === 'PGRST116') {
      return null; // Not found
    }
    logger.error(`Failed to get developer by email ${email}:`, error);
    throw error;
  }

  return data as DeveloperAccount;
}

export async function getSaasInstance(saasId: string) {
  const { data, error } = await supabaseAdmin
    .from('saas_instances')
    .select('*')
    .eq('id', saasId)
    .single();

  if (error) {
    logger.error(`Failed to get SaaS instance ${saasId}:`, error);
    throw error;
  }

  return data as SaasInstance;
}

export async function getDeveloperSaasInstances(developerId: string) {
  const { data, error } = await supabaseAdmin
    .from('saas_instances')
    .select('*')
    .eq('developer_id', developerId)
    .is('deleted_at', null)
    .order('created_at', { ascending: false });

  if (error) {
    logger.error(`Failed to list SaaS instances for developer ${developerId}:`, error);
    throw error;
  }

  return (data || []) as SaasInstance[];
}

export async function getApiKeysByDeveloper(developerId: string) {
  const { data, error } = await supabaseAdmin
    .from('api_keys')
    .select('*')
    .eq('developer_id', developerId)
    .eq('is_active', true)
    .order('created_at', { ascending: false });

  if (error) {
    logger.error(`Failed to list API keys for developer ${developerId}:`, error);
    throw error;
  }

  return (data || []) as ApiKey[];
}

export async function getRevenueForDeveloper(developerId: string, limit = 100) {
  const { data, error } = await supabaseAdmin
    .from('revenue_entries')
    .select('*')
    .eq('developer_id', developerId)
    .order('created_at', { ascending: false })
    .limit(limit);

  if (error) {
    logger.error(`Failed to get revenue for developer ${developerId}:`, error);
    throw error;
  }

  return (data || []) as RevenueEntry[];
}

export default {
  supabaseAdmin,
  supabasePublic,
};
