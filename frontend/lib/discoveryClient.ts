// Browser only. Calls a Discovery server route as the signed-in person, for the open company.
import { ApiError } from '@/lib/api';
import { currentTenantId } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';

export async function route<T>(path: string, body: Record<string, unknown> = {}): Promise<T> {
  const [{ data }, tenant] = await Promise.all([getSupabase().auth.getSession(), currentTenantId()]);
  const response = await fetch(`/api/discovery/${path}`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${data.session?.access_token || ''}` },
    body: JSON.stringify({ tenant, ...body })
  }).catch(() => { throw new ApiError('We can’t reach ErpJoy right now. Check your connection and try again.', 0); });
  const json = await response.json().catch(() => null);
  if (!response.ok) throw new ApiError(json?.error || 'That didn’t work. Please try again.', response.status);
  return json as T;
}
