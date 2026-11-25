import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useRef, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import IntegrationsNav from '@/components/IntegrationsNav';
import Skeleton from '@/components/Skeleton';
import { PROVIDERS, Provider } from '@/lib/connectors';
import { intelligence } from '@/lib/intelligence';

// Where QuickBooks, Xero and Shopify send people back after they sign in. The code is passed to
// the server (pages/api/intelligence/oauth/finish), which swaps it for tokens and stores them.

export default function CallbackPage() {
  return <AppShell><Callback /></AppShell>;
}

function Callback() {
  const router = useRouter();
  const [state, setState] = useState<{ ok?: boolean; name?: string; error?: string; provider?: Provider } | null>(null);
  const started = useRef(false);

  useEffect(() => {
    if (!router.isReady || started.current) return;
    started.current = true;
    const query = Object.fromEntries(Object.entries(router.query).map(([k, v]) => [k, Array.isArray(v) ? v[0] : String(v ?? '')]));
    const [provider, ...rest] = String(query.state || '').split('.');
    if (query.error) { setState({ error: query.error_description || 'The sign-in was cancelled.', provider: provider as Provider }); return; }
    if (!PROVIDERS[provider as Provider]) { setState({ error: 'This link didn’t come from a connector sign-in.' }); return; }
    intelligence<{ ok: boolean; name: string }>('oauth/finish', {
      provider, state: rest.join('.'), code: query.code, realmId: query.realmId, query: provider === 'shopify' ? query : undefined
    })
      .then((r) => { setState({ ok: true, name: r.name, provider: provider as Provider }); router.replace({ pathname: router.pathname, query: {} }, undefined, { shallow: true }); })
      .catch((err) => setState({ error: err.message, provider: provider as Provider }));
  }, [router.isReady]);

  return (
    <div className="stack">
      <IntegrationsNav />
      <div className="card" role="status" aria-live="polite" aria-busy={!state}>
        {!state && <div style={{ display: 'grid', gap: 10, padding: 24 }}><Skeleton width="40%" height={18} /><Skeleton width="70%" height={12} /></div>}
        {state?.ok && (
          <EmptyState tone="done" icon="check" title={`${PROVIDERS[state.provider!].name} is connected`} line={`Signed in to ${state.name}. Choose what to bring in; you’ll see a dry run before anything is made.`}
            action={{ label: 'Back to connectors', href: '/dashboard/integrations/connectors' }} />
        )}
        {state?.error && (
          <EmptyState icon="error" title="Not connected" line={state.error} action={{ label: 'Back to connectors', href: '/dashboard/integrations/connectors' }} />
        )}
      </div>
      {state?.ok && <p className="muted small">Tokens are kept encrypted in Supabase Vault. <Link href="/dashboard/integrations/connectors">Disconnect</Link> at any time.</p>}
    </div>
  );
}
