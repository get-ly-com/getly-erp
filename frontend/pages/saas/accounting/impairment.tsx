import { FormEvent, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import k from '@/styles/accounting.module.css';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function Impairment() {
  return <AppShell><ImpairmentApp /></AppShell>;
}

type Asset = { id: string; name: string; cost: number; carrying: number; impaired: number };
type Test = { id: string; asset: string; test_date: string; carrying_before: number; recoverable_amount: number; amount: number; reason: string };

function ImpairmentApp() {
  const [data, setData] = useState<{ assets: Asset[]; tests: Test[] } | null>(null);
  const [form, setForm] = useState<null | { asset: Asset; date: string; recoverable: string; reason: string }>(null);
  const [error, setError] = useState('');
  const [q, setQ] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc('accounting', 'impairment_overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => { load(); }, []);

  const save = (event: FormEvent) => {
    event.preventDefault();
    if (!form) return;
    return run(async () => {
      try {
        const result = await rpc<any>('accounting', 'test_impairment', {
          p_asset: form.asset.id, p_date: form.date, p_recoverable: Number(form.recoverable), p_reason: form.reason
        });
        if (result.amount > 0) toast.success('Impairment loss posted', { detail: `${money(result.amount)} written off ${form.asset.name}` });
        else if (result.amount < 0) toast.success('Impairment reversed', { detail: `${money(-result.amount)} added back to ${form.asset.name}` });
        else toast.success(result.message);
        setForm(null);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  if (!data) {
    return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Impairment didn’t load" message={error} onRetry={load} /> : <SkeletonTable rows={4} columns={5} />}</div>;
  }

  const yearAgo = new Date(Date.now() - 365 * 86400000).toISOString().slice(0, 10);
  const testedRecently = new Set(data.tests.filter((t) => String(t.test_date) >= yearAgo).map((t) => t.asset));
  const untested = data.assets.filter((a) => !testedRecently.has(a.name));
  const needle = q.trim().toLowerCase();
  const shownAssets = data.assets.filter((a) => !needle || a.name.toLowerCase().includes(needle));
  const gap = form ? Number(form.asset.carrying) - Number(form.recoverable || 0) : 0;

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Impairment" line="IAS 36: when there's a sign an asset is worth less (damage, falling prices, lower use), compare its carrying amount with its recoverable amount." />

      <ErrorNotice message={error} onRetry={load} />

      {form && (
        <form className="card" onSubmit={save}>
          <h2>Test {form.asset.name}</h2>
          <p className="muted">Carrying amount now: {money(form.asset.carrying)}. Run depreciation up to the test date first.</p>
          <div className="form-grid">
            <label>Test date<input required type="date" max={today()} value={form.date} onChange={(e) => setForm({ ...form, date: e.target.value })} /></label>
            <label>Recoverable amount<input required type="number" min="0" step="0.01" value={form.recoverable} onChange={(e) => setForm({ ...form, recoverable: e.target.value })} /></label>
            <label>What happened, and how you valued it<input required maxLength={500} placeholder="e.g. Damaged in flood; fair value less costs to sell from dealer quote" value={form.reason} onChange={(e) => setForm({ ...form, reason: e.target.value })} /></label>
          </div>
          <p className="muted">
            Recoverable amount is the higher of fair value less costs of disposal and value in use.
            {form.recoverable && (gap > 0 ? ` This books an impairment loss of ${money(gap)}.` : form.asset.impaired > 0 ? ' This reverses past impairment, up to the value the asset would have had without it.' : ' No impairment: the asset is worth at least its carrying amount.')}
          </p>
          <div className="form-actions">
            <button type="button" onClick={() => setForm(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Record test</button>
          </div>
        </form>
      )}

      {data.assets.length > 0 && untested.length > 0 && (
        <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            <li><b>{untested.length}</b> of {data.assets.length} {data.assets.length === 1 ? 'asset has' : 'assets have'} not been tested in the last 12 months. Review them for signs of impairment at each reporting date.</li>
          </ul>
        </div>
      )}

      <div className="card table-wrap" aria-live="polite">
        {data.assets.length > 8 && (
          <div className={k.listBar}>
            <label className={k.search}><span className="sr-only">Search assets</span>
              <input type="search" placeholder="Search assets" value={q} onChange={(e) => setQ(e.target.value)} /></label>
          </div>
        )}
        {data.assets.length === 0 ? (
          <EmptyState compact icon="money" title="No active assets" line="Add assets on Fixed assets first." />
        ) : shownAssets.length === 0 ? (
          <EmptyState compact icon="search" title="No assets match" line="Try another search." action={{ label: 'Clear filters', onClick: () => setQ('') }} />
        ) : (
          <table className={k.collapse}>
            <thead><tr><th>Asset</th><th className={`num ${k.lo}`}>Cost</th><th className="num">Impaired so far</th><th className="num">Carrying amount</th><th /></tr></thead>
            <tbody>
              {shownAssets.map((a) => (
                <tr key={a.id}>
                  <td>{a.name}{!testedRecently.has(a.name) && <span className="muted small"> · not tested this year</span>}</td>
                  <td className={`num ${k.lo}`}>{money(a.cost)}</td>
                  <td className="num">{Number(a.impaired) ? money(a.impaired) : '—'}</td>
                  <td className="num">{money(a.carrying)}</td>
                  <td className="num"><button type="button" className="ghost small" aria-label={`Test ${a.name}`} onClick={() => setForm({ asset: a, date: today(), recoverable: '', reason: '' })}>Test</button></td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      {data.tests.length > 0 && (
        <div className="card table-wrap">
          <h2>Impairment tests</h2>
          <table className={k.collapse}>
            <thead><tr><th>Date</th><th>Asset</th><th className={`num ${k.lo}`}>Carrying before</th><th className={`num ${k.lo}`}>Recoverable</th><th className="num">Loss / (reversal)</th><th className={k.lo}>Reason</th></tr></thead>
            <tbody>
              {data.tests.map((t) => (
                <tr key={t.id}>
                  <td>{formatDate(t.test_date)}</td><td>{t.asset}</td>
                  <td className={`num ${k.lo}`}>{money(t.carrying_before)}</td><td className={`num ${k.lo}`}>{money(t.recoverable_amount)}</td>
                  <td className="num">{Number(t.amount) >= 0 ? money(t.amount) : `(${money(-t.amount)})`}</td>
                  <td className={`muted ${k.lo}`}>{t.reason}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
