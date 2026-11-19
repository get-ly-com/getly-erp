// Browser side: calls our partner routes (card issuing, travel booking) as the signed-in person.
// The partner keys stay on the server; these routes read them from Vault.
import { currentTenantId } from './db';
import { getSupabase } from './supabase';

export async function partnerPost<T = any>(path: string, body: Record<string, unknown>): Promise<T> {
  const [{ data: session }, tenant] = await Promise.all([getSupabase().auth.getSession(), currentTenantId()]);
  const response = await fetch(path, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${session.session?.access_token || ''}` },
    body: JSON.stringify({ tenant, ...body })
  });
  const json = await response.json().catch(() => null);
  if (!response.ok) throw new Error(json?.error || 'That didn’t work. Please try again.');
  return json as T;
}
