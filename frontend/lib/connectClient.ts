// Browser side: POSTs to this site's own API routes with the signed-in person's token and the
// open company, the same way lib/intelligence does for /api/intelligence.
import { ApiError } from './api';
import { currentTenantId } from './db';
import { getSupabase } from './supabase';

export async function post<T = any>(path: string, body: Record<string, unknown> = {}): Promise<T> {
  const [{ data }, tenant] = await Promise.all([getSupabase().auth.getSession(), currentTenantId()]);
  let response: Response;
  try {
    response = await fetch(path, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${data.session?.access_token || ''}` },
      body: JSON.stringify({ tenant, ...body })
    });
  } catch {
    throw new ApiError('We can’t reach Get-ly right now. Check your connection and try again.', 0);
  }
  const json = await response.json().catch(() => null);
  if (!response.ok) throw new ApiError(json?.error || 'That didn’t work. Please try again.', response.status);
  return json as T;
}

export const connectApi = <T = any>(action: string, body: Record<string, unknown> = {}) => post<T>(`/api/connect/${action}`, body);
export const gocardlessApi = <T = any>(action: string, body: Record<string, unknown> = {}) => post<T>(`/api/banking/gocardless/${action}`, body);
