import { FormEvent, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import ManufacturingNav from '@/components/ManufacturingNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { money, removeRecord, useQualityOverview } from '@/components/QualityKit';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function QualityCostsPage() {
  return <AppShell><QualityCosts /></AppShell>;
}

const PARTS = [
  { key: 'prevention', label: 'Preventing problems', note: 'Training, better tools, planning' },
  { key: 'appraisal', label: 'Checking for problems', note: 'Inspections, tests, audits' },
  { key: 'internal_failure', label: 'Problems caught in-house', note: 'Scrap and rework from problem reports' },
  { key: 'external_failure', label: 'Problems customers found', note: 'From customer complaint reports' }
] as const;

function QualityCosts() {
  const canEdit = useAccount()?.canEdit;
  const { data, error, setError, load } = useQualityOverview();
  const [form, setForm] = useState({ category: 'prevention', amount: '', spent_on: new Date().toISOString().slice(0, 10), note: '' });
  const { busy, run } = useSubmit();

  const add = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try {
        await rpc('mfg', 'qm_add_cost', { p_category: form.category, p_amount: Number(form.amount), p_spent_on: form.spent_on, p_note: form.note });
        toast.success('Cost added');
        setForm((f) => ({ ...f, amount: '', note: '' }));
        await load();
      } catch (err: any) { setError(err.message); }
    });
  };
  const del = (id: string) => run(async () => {
    try { await removeRecord('cost', id, 'this cost', load); } catch (err: any) { setError(err.message); }
  });

  const t = data?.cost_totals;
  const total = t ? Number(t.prevention) + Number(t.appraisal) + Number(t.internal_failure) + Number(t.external_failure) : 0;
  const failure = t ? Number(t.internal_failure) + Number(t.external_failure) : 0;

  return (
    <>
      <ManufacturingNav />
      <div className="page-head">
        <div>
          <h1>Quality costs and suppliers</h1>
          <p className="muted">What quality costs you over the last 12 months, and which suppliers send the most problems.</p>
        </div>
      </div>
      <ErrorNotice message={error} onRetry={() => load()} />

      {!data ? (error ? null : <SkeletonTable rows={4} columns={4} />) : (
        <>
          <div className="card">
            <h2>Cost of quality</h2>
            <table>
              <thead><tr><th>Part</th><th>What counts</th><th>Amount</th><th>Share</th></tr></thead>
              <tbody>
                {PARTS.map((p) => (
                  <tr key={p.key}>
                    <td>{p.label}</td><td className="muted">{p.note}</td><td>{money(t?.[p.key])}</td>
                    <td>{total > 0 ? `${Math.round((Number(t?.[p.key]) / total) * 100)}%` : '—'}</td>
                  </tr>
                ))}
                <tr><td><strong>Total</strong></td><td /><td><strong>{money(total)}</strong></td><td /></tr>
              </tbody>
            </table>
            {total > 0 && (
              <p className="muted">
                Why? {failure > total / 2
                  ? `${Math.round((failure / total) * 100)}% goes on problems that already happened. Spending more on preventing and checking usually costs less than scrap, rework and complaints.`
                  : 'Most of the money goes on preventing and checking, which is the healthy way round.'}
              </p>
            )}
          </div>

          {canEdit && (
            <form className="card" onSubmit={add}>
              <h2>Add prevention or checking cost</h2>
              <div className="form-grid">
                <label>Kind
                  <select value={form.category} onChange={(e) => setForm({ ...form, category: e.target.value })}>
                    <option value="prevention">Preventing problems</option><option value="appraisal">Checking for problems</option>
                  </select>
                </label>
                <label>Amount<input type="number" required min={0.01} step="any" value={form.amount} onChange={(e) => setForm({ ...form, amount: e.target.value })} /></label>
                <label>Date<input type="date" required value={form.spent_on} onChange={(e) => setForm({ ...form, spent_on: e.target.value })} /></label>
                <label>Note<input maxLength={300} value={form.note} onChange={(e) => setForm({ ...form, note: e.target.value })} /></label>
              </div>
              <div className="form-actions"><button className="primary" disabled={busy} aria-busy={busy || undefined}>Add cost</button></div>
            </form>
          )}

          {data.costs.length > 0 && (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Date</th><th>Kind</th><th>Note</th><th>Amount</th><th /></tr></thead>
                <tbody>
                  {data.costs.map((c) => (
                    <tr key={c.id}>
                      <td>{formatDate(c.spent_on)}</td><td>{c.category === 'prevention' ? 'Preventing' : 'Checking'}</td>
                      <td>{c.note || '—'}</td><td>{money(c.amount)}</td>
                      <td>{canEdit && <button onClick={() => del(c.id)}>Delete</button>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}

          <div className="card table-wrap">
            <h2>Supplier quality</h2>
            {data.suppliers.length === 0 ? (
              <EmptyState compact icon="check" title="No supplier problems this year" line="Suppliers show here once a problem report names them as the source." />
            ) : (
              <table>
                <thead><tr><th>Supplier</th><th>Grade</th><th>Score</th><th>Problems</th><th>Late fixes</th><th>Cost</th><th>Why?</th></tr></thead>
                <tbody>
                  {data.suppliers.map((s) => (
                    <tr key={s.supplier}>
                      <td>{s.supplier}</td><td><strong>{s.grade}</strong></td><td>{s.score}</td>
                      <td>{s.ncrs}{s.critical > 0 ? ` (${s.critical} critical)` : ''}</td><td>{s.overdue_fixes}</td>
                      <td>{money(s.failure_cost)}</td><td className="muted">{s.why}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </div>
        </>
      )}
    </>
  );
}
