import { FormEvent, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { SkeletonStats } from '@/components/Skeleton';
import SubscriptionsNav from '@/components/SubscriptionsNav';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// What-if for recurring revenue: change price, cancellations and new sign-ups, see the next months side by side (8030).
export default function WhatIf() {
  return <AppShell><WhatIfApp /></AppShell>;
}

type Form = { name: string; price: string; churn: string; newSubs: string; newMrr: string; months: string };
const blank: Form = { name: '', price: '0', churn: '', newSubs: '', newMrr: '', months: '12' };
const num = (v: string) => (v.trim() === '' ? null : Number(v));

function WhatIfApp() {
  const account = useAccount();
  const canSave = !!account?.isManager;
  const [form, setForm] = useState<Form>(blank);
  const [result, setResult] = useState<any>(null);
  const [saved, setSaved] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const params = (f: Form) => ({
    p_price_pct: Number(f.price || 0), p_churn_pct: num(f.churn), p_new_subs: num(f.newSubs),
    p_new_sub_mrr: num(f.newMrr), p_months: Number(f.months || 12)
  });

  const project = async (f: Form) => {
    try {
      setResult(await rpc<any>('billing', 'w8030_project', params(f)));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  const loadSaved = async () => {
    try { setSaved(await rpc<any[]>('billing', 'w8030_list')); } catch (err: any) { setError(err.message); }
  };

  useEffect(() => { project(blank); loadSaved(); }, []);

  const set = (k: keyof Form) => (e: { target: { value: string } }) => setForm({ ...form, [k]: e.target.value });

  const submit = (e: FormEvent) => { e.preventDefault(); return run(() => project(form)); };

  const save = () => run(async () => {
    if (!form.name.trim()) { toast.error('Give the scenario a name first'); return; }
    try {
      const p = params(form);
      await rpc('billing', 'w8030_save', { p_name: form.name, p_price_pct: p.p_price_pct, p_churn_pct: p.p_churn_pct,
        p_new_subs: p.p_new_subs, p_new_sub_mrr: p.p_new_sub_mrr, p_months: p.p_months });
      toast.success('Scenario saved', { detail: `${form.name} is in your saved list.` });
      await loadSaved();
    } catch (err: any) { toast.error('Could not save the scenario', { detail: err.message }); }
  });

  const open = (w: any) => {
    const f: Form = { name: w.name, price: String(w.price_change_pct ?? 0), churn: w.churn_pct == null ? '' : String(w.churn_pct),
      newSubs: w.new_subs == null ? '' : String(w.new_subs), newMrr: w.new_sub_mrr == null ? '' : String(w.new_sub_mrr), months: String(w.months) };
    setForm(f);
    run(() => project(f));
  };

  const remove = (w: any) => run(async () => {
    try {
      await rpc('billing', 'w8030_delete', { p_id: w.id });
      toast.success('Scenario deleted', { detail: w.name });
      await loadSaved();
    } catch (err: any) { toast.error('Could not delete the scenario', { detail: err.message }); }
  });

  const cur = result?.currency;
  const diff = Number(result?.total_difference || 0);

  return (
    <div className="stack">
      <SubscriptionsNav />
      <div className="page-head">
        <div>
          <h1>What if</h1>
          <p className="muted">Try a price change, fewer cancellations or more sign-ups and see your monthly recurring revenue next to how things are going now. Nothing is changed on any subscription.</p>
        </div>
      </div>

      <ErrorNotice title="Could not work out the projection" message={error} onRetry={() => project(form)} />

      <form className="card" onSubmit={submit}>
        <div className="form-grid">
          <label>Price change (%)<input type="number" step="0.1" min="-90" max="500" value={form.price} onChange={set('price')} /></label>
          <label>Cancellations a month (%)<input type="number" step="0.1" min="0" max="100" value={form.churn} onChange={set('churn')} placeholder={result ? `Now ${result.churn_now_pct}%` : 'As now'} /></label>
          <label>New subscriptions a month<input type="number" step="0.1" min="0" value={form.newSubs} onChange={set('newSubs')} placeholder="As now" /></label>
          <label>Each new one pays a month<input type="number" step="0.01" min="0" value={form.newMrr} onChange={set('newMrr')} placeholder={result ? `Now ${money(result.avg_new_sub_mrr, cur)}` : 'As now'} /></label>
          <label>Months ahead<input type="number" min="1" max="24" value={form.months} onChange={set('months')} /></label>
          {canSave && <label>Name (to save)<input maxLength={120} value={form.name} onChange={set('name')} placeholder="Raise prices 5%" /></label>}
        </div>
        <p className="muted small">Leave a box empty to use what really happened in the last 90 days.</p>
        <div className="row-actions">
          <button className="primary" type="submit" disabled={busy}>Work it out</button>
          {canSave && <button type="button" className="ghost" disabled={busy} onClick={save}>Save scenario</button>}
          <button type="button" className="ghost" disabled={busy} onClick={() => { setForm(blank); run(() => project(blank)); }}>Reset</button>
        </div>
      </form>

      {!result ? (error ? null : <SkeletonStats count={3} />) : Number(result.subscriptions) === 0 && Number(result.new_if_mrr) === 0 ? (
        <div className="card"><EmptyState icon="money" title="No running subscriptions yet" line="Add subscriptions, or enter new sign-ups above to see what they would bring in." /></div>
      ) : (
        <>
          <div className="stats">
            <div className="card"><span className="muted small">Recurring revenue today</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{money(result.start_mrr, cur)}</strong></div>
            <div className="card"><span className="muted small">In {result.months} months, as now</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{money(result.end_as_now, cur)}</strong></div>
            <div className="card"><span className="muted small">In {result.months} months, what if</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{money(result.end_what_if, cur)}</strong></div>
            <div className="card"><span className="muted small">Difference over the whole time</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)', color: diff < 0 ? 'var(--danger, #b42318)' : undefined }}>{diff > 0 ? '+' : ''}{money(diff, cur)}</strong></div>
          </div>

          <details className="card">
            <summary><strong>Why these numbers?</strong></summary>
            <ul>{(result.why || []).map((w: string) => <li key={w}>{w}</li>)}</ul>
          </details>

          <div className="card table-wrap">
            <table>
              <thead><tr><th>Month</th><th className="num">As now</th><th className="num">What if</th><th className="num">Difference</th></tr></thead>
              <tbody>
                {(result.rows || []).map((r: any) => (
                  <tr key={r.month}>
                    <td>{r.month}</td>
                    <td className="num">{money(r.as_now, cur)}</td>
                    <td className="num">{money(r.what_if, cur)}</td>
                    <td className="num">{Number(r.difference) > 0 ? '+' : ''}{money(r.difference, cur)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </>
      )}

      <div className="card table-wrap">
        <h2>Saved scenarios</h2>
        {!saved ? null : saved.length === 0 ? (
          <EmptyState compact icon="money" title="Nothing saved yet" line="Give a scenario a name and save it to compare later." />
        ) : (
          <table>
            <thead><tr><th>Name</th><th className="num">Price</th><th className="num">Cancellations</th><th className="num">New a month</th><th>Saved</th><th /></tr></thead>
            <tbody>
              {saved.map((w) => (
                <tr key={w.id}>
                  <td className="wrap"><strong>{w.name}</strong></td>
                  <td className="num">{Number(w.price_change_pct) > 0 ? '+' : ''}{w.price_change_pct}%</td>
                  <td className="num">{w.churn_pct == null ? 'As now' : `${w.churn_pct}%`}</td>
                  <td className="num">{w.new_subs == null ? 'As now' : w.new_subs}</td>
                  <td>{formatDate(w.created_at)}</td>
                  <td><div className="row-actions">
                    <button type="button" className="small ghost" disabled={busy} onClick={() => open(w)}>Open</button>
                    {canSave && <button type="button" className="small ghost" disabled={busy} onClick={() => remove(w)}>Delete</button>}
                  </div></td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </div>
  );
}
