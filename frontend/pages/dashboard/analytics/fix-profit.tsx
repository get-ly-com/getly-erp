import { useCallback, useEffect, useState } from 'react';
import AnalyticsNav from '@/components/AnalyticsNav';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Diagnose from '@/components/fixprofit/Diagnose';
import Plan from '@/components/fixprofit/Plan';
import Simulate from '@/components/fixprofit/Simulate';
import Track from '@/components/fixprofit/Track';
import { Diagnosis, notReady } from '@/components/fixprofit/types';
import { SkeletonStats } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import s from '@/styles/fixprofit.module.css';

// Fix profit (migration 3030): why are we losing money, what if we change something, a plan with owners, and
// whether it worked. Fixed rules on the company's own books; the optional plain-words summary uses AI only when
// the company switched it on. Owners, admins and accountants can open it, like the CEO view.

type Step = 'diagnose' | 'simulate' | 'plan' | 'track';
const STEPS: [Step, string][] = [['diagnose', 'Diagnose'], ['simulate', 'Simulate'], ['plan', 'Plan'], ['track', 'Track']];

export default function FixProfitPage() {
  return <AppShell><FixProfit /></AppShell>;
}

function FixProfit() {
  const account = useAccount();
  const [step, setStep] = useState<Step>('diagnose');
  const [data, setData] = useState<Diagnosis | null>(null);
  const [error, setError] = useState('');
  const [picked, setPicked] = useState<string[]>([]);

  const load = useCallback(async () => {
    try { setData(await rpc<Diagnosis>('analytics', 'fix_diagnose')); setError(''); } catch (err: any) { setError(err.message || 'Could not load'); }
  }, []);
  useEffect(() => { if (account?.tenantId) load(); }, [account?.tenantId, load]);

  const head = (
    <div className="page-head">
      <div>
        <h1>Fix profit</h1>
        <p className="muted">Why you are losing money, what would change it, who does what, and whether it worked. Worked out from your own books.</p>
      </div>
    </div>
  );

  if (error && notReady(error)) {
    return <div className="stack"><AnalyticsNav />{head}<EmptyState icon="receipt_long" title="Not switched on yet" line="This page needs an update to the database that has not been applied yet." /></div>;
  }

  return (
    <div className="stack">
      <AnalyticsNav />
      {head}
      <nav className={s.steps} aria-label="Steps">
        {STEPS.map(([id, label], n) => (
          <button key={id} type="button" className={`${s.step} ${step === id ? s.stepOn : ''}`} aria-current={step === id ? 'step' : undefined} onClick={() => setStep(id)}>
            <span className={s.stepNum}>{n + 1}</span>{label}
          </button>
        ))}
      </nav>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {step === 'diagnose' && (data ? <Diagnose data={data} picked={picked} onPick={setPicked} onPlan={() => setStep('plan')} /> : !error && <SkeletonStats />)}
      {step === 'simulate' && <Simulate />}
      {step === 'plan' && <Plan causes={(data?.causes || []).filter((c) => picked.includes(c.key))} currency={data?.base || 'USD'} onDone={() => setStep('track')} />}
      {step === 'track' && <Track />}
    </div>
  );
}
