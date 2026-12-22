import type { NextApiRequest } from 'next';
import { createClient, SupabaseClient } from '@supabase/supabase-js';

export type ApiTenant = {
  id: string;            // the company (tenant) id
  user_id: string;       // the signed-in person
  userId: string;        // same as user_id, kept for older callers
  client: SupabaseClient; // acts as that person, so row-level security applies to every query
};

// Who is calling an API route, and for which company.
// The bearer token is checked with Supabase (never just decoded), and the company must be one the
// person belongs to. Pass X-Tenant-Id to pick a company; otherwise their first one is used.
export async function getCurrentTenant(req: NextApiRequest): Promise<ApiTenant | null> {
  const header = req.headers.authorization || '';
  const token = header.startsWith('Bearer ') ? header.slice(7).trim() : '';
  if (!token) return null;

  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const anon = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  if (!url || !anon) return null;

  const client = createClient(url, anon, {
    global: { headers: { Authorization: `Bearer ${token}` } },
    auth: { persistSession: false, autoRefreshToken: false }
  });

  try {
    const { data: { user }, error } = await client.auth.getUser(token);
    if (error || !user) return null;

    const asked = typeof req.headers['x-tenant-id'] === 'string' ? req.headers['x-tenant-id'] : '';
    if ((user.app_metadata as any)?.temp_access) {   // a temporary access link: its one company, while the link is on
      const { data: guest } = await client.rpc('temp_access_boot');
      const id = guest?.tenant?.id;
      return id && (!asked || asked === id) ? { id, user_id: user.id, userId: user.id, client } : null;
    }
    let query = client.from('tenant_members').select('tenant_id').eq('user_id', user.id);
    if (asked) query = query.eq('tenant_id', asked);
    const { data: member } = await query.limit(1).maybeSingle();
    if (!member?.tenant_id) return null;

    return { id: member.tenant_id, user_id: user.id, userId: user.id, client };
  } catch {
    return null;
  }
}
