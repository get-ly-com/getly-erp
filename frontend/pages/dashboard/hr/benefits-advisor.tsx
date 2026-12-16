import Link from 'next/link';
import { FormEvent, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Help me choose (8113): three plain questions, then every open benefit I can join, scored by published rules,
// with the reasons behind each score. Nothing is enrolled here; the person enrols on My benefits.
export default function BenefitsAdvisor() {
  return <AppShell><AdvisorApp /></AppShell>;
}

type Cover = 'me' | 'partner' | 'children' | 'family';
type Usage = 'low' | 'medium' | 'high';
type Option = { window_id: string; window: string; plan: string; kind: string | null; provider: string | null; closes_on: string;
  tier: string; employee_cost: number; employer_cost: number; score: number; why: string[] };
type Result = { employee: boolean; currency?: string; tier?: string; notes?: string[]; options?: Option[] };

const TIER_LABEL: Record<string, string> = {
  employee: 'Just me', employee_spouse: 'Me + spouse or partner', employee_children: 'Me + children', family: 'Family'
};

function AdvisorApp() {
  const [cover, setCover] = useState<Cover>('me');
  const [usage, setUsage] = useState<Usage>('medium');
  const [budget, setBudget] = useState('');
  const [result, setResult] = useState<Result | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const ask = (e?: FormEvent) => {
    e?.preventDefault();
    run(async () => {
      try {
        setResult(await rpc<Result>('comp', 'bn8113_advise', { p_answers: { cover, usage, budget: budget.trim() } }));
        setError('');
      } catch (err: any) {
        setError(err.message);
        toast.error('Could not work out a suggestion', { detail: err.message });
      }
    });
  };

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Help me choose a benefit</h1>
          <p className="muted">Answer three questions and we show the open benefits you can join, best fit first, with the reasons. You still choose and enrol yourself.</p>
        </div>
        <div className="row-actions"><Link className="button" href="/dashboard/hr/my-benefits">My benefits</Link></div>
      </div>

      <form className="card stack" onSubmit={ask}>
        <div>
          <strong>1. Who needs cover?</strong>
          <Segmented<Cover> label="Who needs cover" value={cover} onChange={setCover}
            options={[{ value: 'me', label: 'Just me' }, { value: 'partner', label: 'Me and my partner' }, { value: 'children', label: 'Me and my children' }, { value: 'family', label: 'My whole family' }]} />
        </div>
        <div>
          <strong>2. How often do you expect to use it?</strong>
          <Segmented<Usage> label="How often" value={usage} onChange={setUsage}
            options={[{ value: 'low', label: 'Rarely' }, { value: 'medium', label: 'Sometimes' }, { value: 'high', label: 'Often' }]} />
        </div>
        <label><strong>3. Most you want to pay each month (optional)</strong>
          <input type="number" min={0} step="0.01" value={budget} onChange={(e) => setBudget(e.target.value)} placeholder="Leave empty if cost does not matter" />
        </label>
        <div><button className="primary" type="submit" disabled={busy}>{busy ? 'Working it out…' : 'Show my best options'}</button></div>
      </form>

      {error && <ErrorNotice title="Could not work out a suggestion" message={error} onRetry={() => ask()} />}
      {result && <Results result={result} />}
    </div>
  );
}

function Results({ result }: { result: Result }) {
  if (!result.employee) return <div className="card"><EmptyState icon="team" title="No employee record" line="Suggestions show once HR links your login to your employee record." /></div>;
  const options = result.options || [];
  return (
    <div className="stack">
      {(result.notes || []).map((n) => <div key={n} className="card"><p>{n}</p></div>)}
      {!options.length
        ? <div className="card"><EmptyState icon="inbox" title="No open benefits right now" line="When HR opens enrolment for a plan you can join, it shows here." /></div>
        : options.map((o, i) => (
          <div key={o.window_id} className="card stack">
            <div className="page-head">
              <div>
                <h2>{i === 0 ? 'Best fit: ' : ''}{o.plan}</h2>
                <p className="muted small">{[o.kind, o.provider].filter(Boolean).join(' · ')} · enrol by {formatDate(o.closes_on)}</p>
              </div>
              <span className="badge">{o.score} / 100</span>
            </div>
            <p>{TIER_LABEL[o.tier] || o.tier}: you pay {money(o.employee_cost, result.currency)} a month, the company pays {money(o.employer_cost, result.currency)}.</p>
            <details>
              <summary>Why this score?</summary>
              <ul>{o.why.map((w) => <li key={w} className="small">{w}</li>)}</ul>
            </details>
          </div>
        ))}
    </div>
  );
}
