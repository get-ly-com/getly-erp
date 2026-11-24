import { getSupabase } from '@/lib/supabase';

// Where someone goes right after signing in. One decision for every way in (password, two-factor, SSO):
//   1. the page they were trying to open (?next=), if it is a page inside the app
//   2. Get-ly's own platform admins go to the platform panel
//   3. someone with no company yet goes to set one up
//   4. everyone else goes to Today, which shows what is theirs
// Customers and suppliers never come through here: they sign in to their company's portal with an emailed link.

const NOT_A_LANDING = ['/login', '/mfa', '/reset-password'];

export function safeNext(value: unknown): string | null {
  const text = typeof value === 'string' ? value : '';
  if (!text.startsWith('/') || text.startsWith('//') || text.includes('\\')) return null;
  if (NOT_A_LANDING.some((p) => text === p || text.startsWith(`${p}?`) || text.startsWith(`${p}/`))) return null;
  return text;
}

export async function landingFor(next?: unknown): Promise<string> {
  const wanted = safeNext(next);
  if (wanted) return wanted;
  const db = getSupabase();
  try {
    const [{ data: admin }, { count }] = await Promise.all([
      db.schema('public').rpc('platform_admin_me'),
      db.from('tenant_members').select('tenant_id', { count: 'exact', head: true })
    ]);
    if (admin === true) return '/dashboard/platform';
    if (!count) return '/onboarding';
  } catch {
    // Can't tell just now: Today works for everyone and sends anyone without a company to set-up
  }
  return '/dashboard/today';
}

// After the password: anyone with two-factor on is asked for their code first, then goes on
export async function afterSignIn(next?: unknown): Promise<string> {
  const dest = await landingFor(next);
  const { data: level } = await getSupabase().auth.mfa.getAuthenticatorAssuranceLevel();
  return level?.nextLevel === 'aal2' && level.currentLevel !== 'aal2' ? `/mfa?next=${encodeURIComponent(dest)}` : dest;
}
