import { BASICS, type ModuleState } from './installedModules';
import { ALL_PRODUCTS, type NavProduct } from './nav';
import { getSupabase } from './supabase';

// The free plan (migration 8780): CRM free for good, 2 modules of the company's choice free for 15 days,
// and any other module by asking. Asking puts a lead and a task on ErpJoy's own CRM, so someone
// contacts the company the way it chose.

export const FREE_MODULE = 'crm';
export const TRIAL_PICKS = 2;
export const TRIAL_DAYS = 15;

export type Channel = 'whatsapp' | 'call' | 'sms' | 'email';
export type Contact = { channel: Channel; phone: string };
export const CHANNELS: { key: Channel; label: string; by: string }[] = [
  { key: 'whatsapp', label: 'WhatsApp', by: 'on WhatsApp' },
  { key: 'call', label: 'Phone call', by: 'by phone' },
  { key: 'sms', label: 'SMS', by: 'by SMS' },
  { key: 'email', label: 'Email', by: 'by email' }
];
export const byChannel = (channel?: Channel | null) => CHANNELS.find((c) => c.key === channel)?.by || '';

// Same rule as the database: anything but email needs a phone number of at least 7 digits
export const canReach = (c: Contact): boolean => c.channel === 'email' || c.phone.replace(/\D/g, '').length >= 7;

// Every module that can be tried or asked for: not the basics every company gets, and not the free one
export const TRIAL_CHOICES: NavProduct[] = ALL_PRODUCTS.filter((p) => !p.alias && !p.within && !BASICS.has(p.key) && p.key !== 'brain' && p.key !== FREE_MODULE);

export async function startTrial(tenantId: string, modules: string[]): Promise<ModuleState> {
  const { data, error } = await getSupabase().schema('public').rpc('start_trial', { p_tenant: tenantId, p_modules: modules });
  if (error) throw error;
  return data as ModuleState;
}

// Without a contact the database uses the one given last time
export async function requestModules(tenantId: string, modules: string[], contact?: Contact, name?: string): Promise<ModuleState> {
  const { data, error } = await getSupabase().schema('public').rpc('request_modules', {
    p_tenant: tenantId, p_modules: modules, p_channel: contact?.channel || null, p_phone: contact?.phone.trim() || null, p_name: name?.trim() || null
  });
  if (error) throw error;
  return data as ModuleState;
}
