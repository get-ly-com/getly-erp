// Live sheet feeds (migration 8688): managers make a secret CSV link for Google Sheets / Excel,
// see it once, list feeds with their use, and revoke them.
import { useCallback, useEffect, useState } from 'react';
import { getSupabase } from '@/lib/supabase';

type Feed = {
  id: string; name: string; report: string; period: string; created_at: string; created_by: string | null;
  last_used_at: string | null; use_count: number; revoked_at: string | null;
};

const REPORTS: Record<string, string> = {
  trial_balance: 'Trial balance',
  profit_and_loss: 'Profit and loss',
  balance_sheet: 'Balance sheet',
  open_invoices: 'Open invoices',
  open_bills: 'Open bills',
};
const PERIODS: Record<string, string> = {
  this_month: 'This month', last_month: 'Last month', this_quarter: 'This quarter', this_year: 'This year',
  last_year: 'Last year', last_12_months: 'Last 12 months', last_12_months_by_month: 'Last 12 months, by month',
};
const USES_PERIOD = new Set(['profit_and_loss']);

const when = (v: string | null) => (v ? new Date(v).toLocaleString() : 'Never');
const rpc = (name: string, args: Record<string, unknown>) => getSupabase().schema('accounting').rpc(name, args);

export default function SheetFeeds({ tenantId }: { tenantId: string }) {
  const [feeds, setFeeds] = useState<Feed[]>([]);
  const [name, setName] = useState('');
  const [report, setReport] = useState('profit_and_loss');
  const [period, setPeriod] = useState('this_year');
  const [url, setUrl] = useState('');
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);

  const load = useCallback(async () => {
    const { data, error: err } = await rpc('sheet_feed_list', { p_tenant: tenantId });
    if (err) return setError(err.message);
    setFeeds((data as Feed[]) || []);
  }, [tenantId]);

  useEffect(() => { load(); }, [load]);

  const create = async () => {
    if (!name.trim()) return setError('Give the feed a name');
    setBusy(true); setError(''); setUrl('');
    const { data, error: err } = await rpc('sheet_feed_create', {
      p_tenant: tenantId, p_name: name.trim(), p_report: report, p_period: USES_PERIOD.has(report) ? period : 'this_year',
    });
    setBusy(false);
    if (err) return setError(err.message);
    setUrl(`${window.location.origin}/api/sheets/${(data as { token: string }).token}`);
    setName('');
    load();
  };

  const revoke = async (feed: Feed) => {
    if (!window.confirm(`Revoke "${feed.name}"? Sheets using this link will stop updating.`)) return;
    const { error: err } = await rpc('sheet_feed_revoke', { p_tenant: tenantId, p_feed: feed.id });
    if (err) return setError(err.message);
    load();
  };

  return (
    <section style={{ display: 'grid', gap: 16 }}>
      <div>
        <h2 style={{ margin: 0 }}>Live Excel and Google Sheets feeds</h2>
        <p style={{ margin: '4px 0 0', opacity: 0.75 }}>
          A secret link that returns a report as CSV. Anyone with the link can read the report, so treat it like a password.
          Each feed answers up to 60 times an hour and follows your export rules.
        </p>
      </div>

      <div style={{ display: 'flex', flexWrap: 'wrap', gap: 8, alignItems: 'end' }}>
        <label>Name<br /><input value={name} maxLength={80} onChange={(e) => setName(e.target.value)} placeholder="Monthly P&L for the bank" /></label>
        <label>Report<br />
          <select value={report} onChange={(e) => setReport(e.target.value)}>
            {Object.entries(REPORTS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </label>
        {USES_PERIOD.has(report) && (
          <label>Period<br />
            <select value={period} onChange={(e) => setPeriod(e.target.value)}>
              {Object.entries(PERIODS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
            </select>
          </label>
        )}
        <button type="button" onClick={create} disabled={busy}>{busy ? 'Creating…' : 'Create feed'}</button>
      </div>

      {error && <p role="alert" style={{ color: '#b42318', margin: 0 }}>{error}</p>}

      {url && (
        <div role="status" style={{ border: '1px solid #d0d5dd', borderRadius: 8, padding: 12 }}>
          <strong>Copy this link now. It will not be shown again.</strong>
          <div style={{ display: 'flex', gap: 8, marginTop: 8 }}>
            <input readOnly value={url} style={{ flex: 1, fontFamily: 'monospace' }} onFocus={(e) => e.target.select()} />
            <button type="button" onClick={() => navigator.clipboard?.writeText(url)}>Copy</button>
          </div>
          <p style={{ margin: '8px 0 0', fontSize: 13 }}>
            Google Sheets: <code>=IMPORTDATA(&quot;{url}&quot;)</code>. Excel: Data, Get Data, From Web, paste the link.
          </p>
        </div>
      )}

      <table style={{ width: '100%', borderCollapse: 'collapse' }}>
        <thead>
          <tr style={{ textAlign: 'left' }}>
            <th>Name</th><th>Report</th><th>Created</th><th>Last used</th><th>Uses</th><th />
          </tr>
        </thead>
        <tbody>
          {feeds.length === 0 && <tr><td colSpan={6} style={{ opacity: 0.7 }}>No feeds yet.</td></tr>}
          {feeds.map((f) => (
            <tr key={f.id} style={{ opacity: f.revoked_at ? 0.5 : 1 }}>
              <td>{f.name}</td>
              <td>{REPORTS[f.report] || f.report}{USES_PERIOD.has(f.report) ? `, ${PERIODS[f.period] || f.period}` : ''}</td>
              <td>{when(f.created_at)}{f.created_by ? ` by ${f.created_by}` : ''}</td>
              <td>{when(f.last_used_at)}</td>
              <td>{f.use_count}</td>
              <td>{f.revoked_at ? `Revoked ${when(f.revoked_at)}` : <button type="button" onClick={() => revoke(f)}>Revoke</button>}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </section>
  );
}
