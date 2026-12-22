import { getSupabase } from './supabase';

// The public property pages call the database as a visitor. Each function checks the address or link itself.
export const visit = async <T = any>(name: string, args: Record<string, unknown>): Promise<T> => {
  const { data, error } = await getSupabase().schema('public').rpc(name, args);
  if (error) throw new Error(error.message || 'That didn’t work. Please try again.');
  return data as T;
};

export const isGone = (message: string) => /isn’t available|no longer on the market/.test(message);
