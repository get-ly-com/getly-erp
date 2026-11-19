import { currentTenantId } from './db';
import { getSupabase } from './supabase';

// Signed-in POST to a Marketing server route (ads, assistant), with the open company
export async function marketingPost<T = any>(path: string, body: Record<string, unknown>): Promise<T> {
  const [{ data }, tenant] = await Promise.all([getSupabase().auth.getSession(), currentTenantId()]);
  const response = await fetch(path, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${data.session?.access_token || ''}` },
    body: JSON.stringify({ ...body, tenant })
  });
  const out = await response.json().catch(() => null);
  if (!response.ok) throw new Error(out?.error || 'That didn’t work. Please try again.');
  return out as T;
}
