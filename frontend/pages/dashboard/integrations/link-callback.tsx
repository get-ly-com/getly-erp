import { useRouter } from 'next/router';
import { useEffect, useRef, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import IntegrationsNav from '@/components/IntegrationsNav';
import Skeleton from '@/components/Skeleton';
import { connectApi } from '@/lib/connectClient';

// Where Google, Microsoft and Slack send people back after they sign in. The server swaps the
// code for tokens (pages/api/connect/finish) and keeps them in Supabase Vault.

const NAMES: Record<string, string> = { gmail: 'Gmail', outlook: 'Outlook', slack: 'Slack' };

export default function LinkCallbackPage() {
  return <AppShell><LinkCallback /></AppShell>;
}

function LinkCallback() {
  const router = useRouter();
  const [state, setState] = useState<{ ok?: boolean; name?: string; error?: string; provider?: string } | null>(null);
  const started = useRef(false);

  useEffect(() => {
    if (!router.isReady || started.current) return;
    started.current = true;
    const q = Object.fromEntries(Object.entries(router.query).map(([k, v]) => [k, Array.isArray(v) ? v[0] : String(v ?? '')]));
    const [head, ...rest] = String(q.state || '').split('.');
    const [provider, mode] = head.split('-');
    if (q.error) { setState({ error: q.error_description || 'The sign-in was cancelled.', provider }); return; }
    if (!NAMES[provider]) { setState({ error: 'This link didn’t come from a Get-ly sign-in.' }); return; }
    connectApi<{ ok: boolean; name: string }>('finish', { provider, mode, state: rest.join('.'), code: q.code })
      .then((r) => { setState({ ok: true, name: r.name, provider }); router.replace({ pathname: router.pathname, query: {} }, undefined, { shallow: true }); })
      .catch((err) => setState({ error: err.message, provider }));
  }, [router.isReady]);

  const back = { label: 'Back to connectors', href: '/dashboard/integrations/connectors' };
  return (
    <div className="stack">
      <IntegrationsNav />
      <div className="card" role="status" aria-live="polite" aria-busy={!state}>
        {!state && <div style={{ display: 'grid', gap: 10, padding: 24 }}><Skeleton width="40%" height={18} /><Skeleton width="70%" height={12} /></div>}
        {state?.ok && <EmptyState tone="done" icon="check" title={`${NAMES[state.provider!]} is connected`} line={`Signed in as ${state.name}.`} action={back} />}
        {state?.error && <EmptyState icon="error" title="Not connected" line={state.error} action={back} />}
      </div>
    </div>
  );
}
