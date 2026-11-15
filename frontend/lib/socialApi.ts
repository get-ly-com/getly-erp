// Browser side: calls the social API routes (pages/api/social) with the signed-in person's token
// and the open company.
import { ApiError } from './api';
import { currentTenantId } from './db';
import { getSupabase } from './supabase';

export async function socialApi<T = any>(path: string, body: Record<string, unknown> = {}): Promise<T> {
  const [{ data }, tenant] = await Promise.all([getSupabase().auth.getSession(), currentTenantId()]);
  let response: Response;
  try {
    response = await fetch(`/api/social/${path}`, {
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
