// Server only: connects a company's own domain to this app. Used by the online shop's domain and the app's own address.
// Vercel issues the HTTPS certificate once the domain is added to the project (only when VERCEL_TOKEN is set here).
const VERCEL_TOKEN = process.env.VERCEL_TOKEN;
const VERCEL_PROJECT = process.env.VERCEL_PROJECT_ID || 'prj_vJRwUttRH7jjyg4k7mQPg1dNsjYp';
const VERCEL_TEAM = process.env.VERCEL_TEAM_ID || 'team_fiKzv2EvZbTQAyE9y8Ay6oI6';
export const TARGET_CNAME = 'cname.vercel-dns.com';
export const TARGET_A = '76.76.21.21';

// Null: the lookup itself failed, which is not the same as "there is no such record"
export async function dns(name: string, type: 'CNAME' | 'A' | 'TXT'): Promise<string[] | null> {
  try {
    const res = await fetch(`https://dns.google/resolve?name=${encodeURIComponent(name)}&type=${type}`, { headers: { accept: 'application/dns-json' }, signal: AbortSignal.timeout(8000) });
    if (!res.ok) return null;
    const body: any = await res.json();
    if (body.Status !== 0 && body.Status !== 3) return null;   // 0 is an answer, 3 is "no such name"
    const all = (body.Answer || []).map((a: any) => String(a.data || ''));
    // A long text record comes in quoted pieces that belong together
    return type === 'TXT' ? all.map((v: string) => v.replace(/^"|"$/g, '').replace(/"\s*"/g, '')) : all.map((v: string) => v.replace(/\.$/, '').toLowerCase());
  } catch {
    return null;
  }
}

export const LOOKUP_FAILED = 'The records could not be looked up just now. Nothing was changed. Try again in a few minutes.';

export const pointsHere = (cname: string[], a: string[]) => cname.some((c) => c === TARGET_CNAME || c.endsWith('.vercel-dns.com')) || a.includes(TARGET_A);

// null: this server cannot add domains itself (no VERCEL_TOKEN), so someone at ErpJoy does it
export async function addToVercel(domain: string): Promise<{ connected: boolean | null; note: string }> {
  if (!VERCEL_TOKEN) return { connected: null, note: '' };
  const q = `teamId=${encodeURIComponent(VERCEL_TEAM)}`;
  const headers = { Authorization: `Bearer ${VERCEL_TOKEN}`, 'Content-Type': 'application/json' };
  const got = await fetch(`https://api.vercel.com/v9/projects/${VERCEL_PROJECT}/domains/${encodeURIComponent(domain)}?${q}`, { headers });
  if (got.status !== 404) return { connected: got.ok, note: '' };
  const add = await fetch(`https://api.vercel.com/v10/projects/${VERCEL_PROJECT}/domains?${q}`, { method: 'POST', headers, body: JSON.stringify({ name: domain }) });
  if (add.ok) return { connected: true, note: '' };
  return { connected: false, note: ((await add.json().catch(() => ({}))) as any)?.error?.message || 'Could not connect the domain' };
}

// When this server cannot ask Vercel: does the address already open ErpJoy over HTTPS? Only call it once DNS points here.
export async function opensErpJoy(domain: string): Promise<boolean> {
  try {
    const res = await fetch(`https://${domain}/api/health`, { redirect: 'error', signal: AbortSignal.timeout(8000) });
    return res.ok;
  } catch { return false; }
}
