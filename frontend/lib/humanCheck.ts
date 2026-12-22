import { getSupabase } from './supabase';

// The robot check at sign-up (Cloudflare Turnstile, migration 9340). Off until an admin switches it on.
// The site key is public. The secret key stays on our server, in pages/api/setup/human-check.ts.
export const SITE_KEY = process.env.NEXT_PUBLIC_TURNSTILE_SITE_KEY || '';
const ROUTE = '/api/setup/human-check';

// Are both keys in place? Asked before the admin may switch the check on.
export async function humanCheckReady(): Promise<boolean> {
  if (!SITE_KEY) return false;
  try { return Boolean((await (await fetch(ROUTE)).json())?.ready); } catch { return false; }
}

// Must this person pass the check before creating a company? If we can't ask, the database still decides.
export async function humanCheckNeeded(): Promise<boolean> {
  const { data } = await getSupabase().rpc('signup_needs_human');
  return data === true;
}

export async function passHumanCheck(answer: string): Promise<void> {
  const { data } = await getSupabase().auth.getSession();
  const res = await fetch(ROUTE, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${data.session?.access_token || ''}` },
    body: JSON.stringify({ answer })
  });
  if (!res.ok) throw new Error((await res.json().catch(() => null))?.error || 'The robot check didn’t work. Please try again.');
}
