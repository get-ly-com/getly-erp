import { useRouter } from 'next/router';
import { useEffect, useRef, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Skeleton from '@/components/Skeleton';
import SocialNav from '@/components/SocialNav';
import { socialApi } from '@/lib/socialApi';

// Where Facebook, LinkedIn, X, TikTok, Google (YouTube) and Pinterest send people back after they sign in. The code goes to
// /api/social/oauth/finish, which swaps it for tokens and stores them in Vault.
// Register this page's address as the redirect URL in each developer app.

const NAMES: Record<string, string> = { meta: 'Facebook and Instagram', linkedin: 'LinkedIn', x: 'X', tiktok: 'TikTok', google: 'YouTube', pinterest: 'Pinterest' };

export default function SocialConnected() {
  return <AppShell><Connected /></AppShell>;
}

function Connected() {
  const router = useRouter();
  const [state, setState] = useState<{ ok?: boolean; accounts?: any[]; error?: string; network?: string } | null>(null);
  const started = useRef(false);

  useEffect(() => {
    if (!router.isReady || started.current) return;
    started.current = true;
    const q = Object.fromEntries(Object.entries(router.query).map(([k, v]) => [k, Array.isArray(v) ? v[0] : String(v ?? '')]));
    const [network, ...rest] = String(q.state || '').split('.');
    if (q.error) { setState({ error: q.error_description || q.error_message || 'The sign-in was cancelled.', network }); return; }
    if (!NAMES[network] || !q.code) { setState({ error: 'This link didn’t come from a social sign-in.' }); return; }
    socialApi<{ ok: boolean; accounts: any[] }>('oauth/finish', { network, state: rest.join('.'), code: q.code })
      .then((r) => { setState({ ok: true, accounts: r.accounts, network }); router.replace({ pathname: router.pathname, query: {} }, undefined, { shallow: true }); })
      .catch((err) => setState({ error: err.message, network }));
  }, [router.isReady]);

  const names = (state?.accounts || []).map((a) => a.handle).join(', ');
  return (
    <div className="stack">
      <SocialNav />
      <div className="card" role="status" aria-live="polite" aria-busy={!state || undefined}>
        {!state && <div style={{ display: 'grid', gap: 10, padding: 24 }} aria-label="Finishing the sign-in"><Skeleton width="40%" height={18} /><Skeleton width="70%" height={12} /></div>}
        {state?.ok && (
          <EmptyState tone="done" icon="check" title={`${NAMES[state.network!]} connected`}
            line={`Connected ${names}. Scheduled posts for ${state.accounts!.length === 1 ? 'it' : 'them'} now go out on their own, and new comments come into the inbox.`}
            action={{ label: 'Back to accounts', href: '/dashboard/social/accounts' }} />
        )}
        {state?.error && <EmptyState icon="error" title="Not connected" line={`${state.error} Go back to Accounts and press Connect to try again.`} action={{ label: 'Back to accounts', href: '/dashboard/social/accounts' }} />}
      </div>
      {state?.ok && <p className="muted small">Sign-ins are kept encrypted in Supabase Vault. You can disconnect at any time on the Accounts page.</p>}
    </div>
  );
}
