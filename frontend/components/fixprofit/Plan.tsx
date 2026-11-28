import Link from 'next/link';
import { useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/fixprofit.module.css';
import { Cause, Owner, isPct } from './types';

// Step 3: chosen causes become ideas on the Brain page (analytics.fix_plan_create -> brain.proposals), each with an
// owner, a due date, a target and a success check. Preparation only: nothing happens until an owner or admin approves
// it on the Brain page, the same approval every other idea goes through.

type Row = { key: string; owner: string; due_on: string; review_days: number; target: string };
const inDays = (n: number) => { const d = new Date(); d.setDate(d.getDate() + n); return d.toISOString().slice(0, 10); };

export default function Plan({ causes, currency, onDone }: { causes: Cause[]; currency: string; onDone: () => void }) {
  const [owners, setOwners] = useState<Owner[]>([]);
  const [rows, setRows] = useState<Row[]>([]);
  const [results, setResults] = useState<{ key: string; created: boolean; reason?: string }[] | null>(null);
  const { busy, run } = useSubmit();

  useEffect(() => {
    rpc<Owner[]>('analytics', 'fix_owners').then((list) => {
      setOwners(list);
      setRows(causes.map((c) => ({ key: c.key, owner: list[0]?.id || '', due_on: inDays(30), review_days: 30, target: '' })));
    }).catch((err: any) => toast.error('Could not load your team', { detail: err.message }));
  }, [causes]);

  if (!causes.length) return <p className="muted">Pick one or more causes in step 1 first.</p>;
  const update = (key: string, change: Partial<Row>) => setRows(rows.map((r) => (r.key === key ? { ...r, ...change } : r)));

  const create = () => run(async () => {
    try {
      const items = rows.map((r) => ({ key: r.key, owner: r.owner, due_on: r.due_on, review_days: r.review_days, ...(r.target.trim() ? { target: Number(r.target) } : {}) }));
      const out = await rpc<{ results: { key: string; created: boolean; reason?: string }[] }>('analytics', 'fix_plan_create', { p_items: items });
      setResults(out.results);
      const made = out.results.filter((x) => x.created).length;
      if (made) toast.success(`${made} ${made === 1 ? 'idea' : 'ideas'} waiting for approval`, { detail: 'Approve them on the Brain page.' });
      else toast.info('No new ideas were added');
    } catch (err: any) {
      toast.error('Could not create the plan', { detail: err.message });
    }
  });

  return (
    <Card title="Plan the fix" aside={<span className="muted small">Nothing changes until it is approved on the Brain page</span>}>
      <div className="stack">
        {causes.map((c) => {
          const r = rows.find((x) => x.key === c.key);
          const res = results?.find((x) => x.key === c.key);
          if (!r) return null;
          const rate = !['overdue', 'idle_stock'].includes(c.key);
          return (
            <section key={c.key} className={s.planRow}>
              <div className={s.causeHead}>
                <strong>{c.title}</strong>
                <span className={s.money}>{money(c.money, currency)}</span>
              </div>
              <ul className={s.list}>{(c.steps || []).map((step) => <li key={step}>{step}</li>)}</ul>
              <div className={s.form}>
                <label>Owner
                  <select value={r.owner} onChange={(e) => update(c.key, { owner: e.target.value })}>
                    {owners.map((o) => <option key={o.id} value={o.id}>{o.name} ({o.role})</option>)}
                  </select>
                </label>
                <label>Due by
                  <input type="date" value={r.due_on} min={inDays(0)} max={inDays(365)} onChange={(e) => update(c.key, { due_on: e.target.value })} />
                </label>
                <label>Check the result after (days)
                  <input type="number" min={rate ? 30 : 7} max={180} value={r.review_days} onChange={(e) => update(c.key, { review_days: Number(e.target.value) })} />
                  <span className="muted small">{rate ? 'At least 30, so a monthly bill or pay run is not missed' : 'Counted from approval'}</span>
                </label>
                <label>Target ({isPct(c.measure.metric) ? 'gross margin %' : c.measure.direction === 'down' ? `${currency}, lower than now` : currency})
                  <input type="number" inputMode="decimal" value={r.target} placeholder={c.measure.direction === 'down' ? 'Blank = half of now' : 'Blank = 2 points up'}
                    onChange={(e) => update(c.key, { target: e.target.value })} />
                  <span className="muted small">{c.measure.metric.endsWith('_30d') ? 'Per 30 days' : isPct(c.measure.metric) ? 'Over the review window' : 'Measured on the day'}</span>
                </label>
              </div>
              {res && <p className={res.created ? `small ${s.good}` : s.warn} style={{ margin: 0 }}>{res.created ? 'Added to the Brain page, waiting for approval.' : res.reason}</p>}
            </section>
          );
        })}
        <div className="row" style={{ gap: 8, flexWrap: 'wrap', justifyContent: 'space-between' }}>
          <span className="muted small">Each becomes an idea on the <Link href="/dashboard/brain">Brain page</Link>. Ideas not decided in 14 days expire.</span>
          <span className="row" style={{ gap: 8 }}>
            {results && <button type="button" className="btn ghost" onClick={onDone}>See tracking</button>}
            <button type="button" className="btn" disabled={busy || !owners.length} onClick={create}>Send for approval</button>
          </span>
        </div>
      </div>
    </Card>
  );
}
