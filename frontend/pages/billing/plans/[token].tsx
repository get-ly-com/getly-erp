import { FormEvent, useEffect, useState } from 'react';
import { useRouter } from 'next/router';
import { fmtMoney, PublicShell } from '@/components/PublicPage';

// Public: a company's pricing page (migration 6971). The customer picks a plan and signs up, then saves their card
// on the company's own payment provider from their subscription page.

type Plan = { id: string; name: string; description: string | null; interval_unit: string; interval_count: number; trial_days: number; price: number; setup_fee: number };

const every = (p: Plan) => (p.interval_count === 1 ? `a ${p.interval_unit}` : `every ${p.interval_count} ${p.interval_unit}s`);

export default function PricingPage() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [plan, setPlan] = useState('');
  const [name, setName] = useState('');
  const [email, setEmail] = useState('');
  const [problem, setProblem] = useState('');
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    if (!token) return;
    fetch(`/api/billing/pricing/${token}`)
      .then(async (r) => { const j = await r.json(); if (!r.ok) throw new Error(j.error || 'Page not found'); setData(j); })
      .catch((err) => setError(err.message));
  }, [token]);

  const signUp = async (e: FormEvent) => {
    e.preventDefault();
    setProblem(''); setBusy(true);
    try {
      const r = await fetch(`/api/billing/pricing/${token}`, {
        method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ plan, name, email })
      });
      const j = await r.json();
      if (!r.ok) throw new Error(j.error || 'That didn’t work. Please try again.');
      window.location.assign(j.next);
    } catch (err: any) {
      setProblem(err.message);
      setBusy(false);
    }
  };

  const chosen: Plan | undefined = data?.plans?.find((p: Plan) => p.id === plan);
  return (
    <PublicShell title={data ? `${data.company}: ${data.title}` : 'Plans'} error={error} loading={!data && !error}>
      {data && (
        <div className="stack">
          <header>
            <p className="muted small">{data.company}</p>
            <h1>{data.title}</h1>
            {data.intro && <p>{data.intro}</p>}
          </header>
          <div role="radiogroup" aria-label="Plans" style={{ display: 'grid', gap: 12, gridTemplateColumns: 'repeat(auto-fit, minmax(200px, 1fr))' }}>
            {data.plans.map((p: Plan) => (
              <label key={p.id} className="card" style={{ cursor: 'pointer', outline: plan === p.id ? '2px solid var(--accent, #2563eb)' : undefined }}>
                <input type="radio" name="plan" value={p.id} checked={plan === p.id} onChange={() => setPlan(p.id)} style={{ marginRight: 8 }} />
                <strong>{p.name}</strong>
                <p style={{ margin: '8px 0 4px', fontSize: 'var(--text-lg, 1.25rem)' }}>{fmtMoney(p.price, data.currency)} <span className="muted small">{every(p)}</span></p>
                {p.trial_days > 0 && <p className="small" style={{ margin: 0 }}>{p.trial_days}-day free trial</p>}
                {Number(p.setup_fee) > 0 && <p className="muted small" style={{ margin: 0 }}>One-off setup {fmtMoney(p.setup_fee, data.currency)}</p>}
                {p.description && <p className="muted small">{p.description}</p>}
              </label>
            ))}
          </div>
          <form className="card stack" onSubmit={signUp}>
            <label>Your name<input required minLength={2} maxLength={120} autoComplete="name" value={name} onChange={(e) => setName(e.target.value)} /></label>
            <label>Email<input required type="email" maxLength={200} autoComplete="email" value={email} onChange={(e) => setEmail(e.target.value)} /></label>
            <p className="muted small" style={{ margin: 0 }}>
              {chosen ? (chosen.trial_days > 0 ? `Your ${chosen.trial_days}-day trial starts today. ` : 'Your first bill is today. ') : ''}
              Next you save a card on {data.company}’s secure payment page, and you can cancel any time from your subscription page.
            </p>
            {problem && <p className="small" role="alert">{problem}</p>}
            <div className="form-actions"><button className="primary" disabled={busy || !plan}>{busy ? 'Signing up…' : 'Continue'}</button></div>
          </form>
        </div>
      )}
    </PublicShell>
  );
}
