import Head from 'next/head';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import OnboardingCustomerView, { CustomerOnboarding } from '@/components/OnboardingCustomerView';
import { getSupabase } from '@/lib/supabase';
import s from '@/styles/customer-onboarding.module.css';

// Public, read-only: a customer opens the onboarding link the team shared. Shows customer-visible
// tasks and milestones only (public.onboarding_shared, migration 853).
export default function SharedOnboarding() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [plan, setPlan] = useState<CustomerOnboarding | null>(null);
  const [state, setState] = useState<'loading' | 'ok' | 'missing'>('loading');

  useEffect(() => {
    if (!token) return;
    getSupabase().schema('public').rpc('onboarding_shared', { p_token: token })
      .then(({ data, error }) => { if (error || !data) setState('missing'); else { setPlan(data as CustomerOnboarding); setState('ok'); } });
  }, [token]);

  return (
    <div className={s.publicShell}>
      <Head><title>{plan ? `${plan.company} onboarding` : 'Onboarding plan'}</title><meta name="robots" content="noindex" /></Head>
      <main className={s.publicBody}>
        {state === 'loading' && <p style={{ textAlign: 'center' }}>Loading…</p>}
        {state === 'missing' && <div className="card"><p style={{ margin: 0, textAlign: 'center' }}>This link has expired or was turned off. Ask your onboarding contact for a new one.</p></div>}
        {state === 'ok' && plan && <>
          <p className="muted" style={{ margin: 0 }}>{plan.company}{plan.customer ? ` for ${plan.customer}` : ''}</p>
          <OnboardingCustomerView plan={plan} />
        </>}
      </main>
    </div>
  );
}
