import { useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import SecurityNav from '@/components/SecurityNav';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { PageHead } from '@/components/AccountingKit';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { DEFAULT_RULES, SENSITIVE_KINDS, limitVerdict, type ExportRules, type SensitiveKind } from '@/lib/exportGuard';

// Export guard (migration 8660): who may export, row limits, hidden columns, and every export made.
// Owners change the rules and answer requests; admins can look. Everyone else sees their own requests.
export default function ExportGuard() {
  return <AppShell><ExportGuardApp /></AppShell>;
}

type LogRow = { id: number; by: string | null; role: string | null; source: string; format: string; rows: number; columns: string[];
  column_count: number; masked: string[]; outcome: 'allowed' | 'masked' | 'approved' | 'needs_approval' | 'blocked'; reason: string | null; at: string };
type Pending = { id: string; by: string | null; source: string; format: string; rows: number; columns: string[]; reason: string | null; at: string; mine: boolean };
type Answered = { id: string; by: string | null; source: string; rows: number; status: 'approved' | 'denied' | 'used'; note: string | null; decided_at: string };
type Overview = {
  rules: ExportRules & { updated_at: string | null };
  counts: { exports_30d: number; rows_30d: number; masked_30d: number; stopped_30d: number };
  pending: Pending[]; answered: Answered[]; log: LogRow[];
};
type Mine = { id: string; source: string; rows: number; status: string; note: string | null; at: string };

const ROLES = [
  { key: 'admin', label: 'Admins' },
  { key: 'accountant', label: 'Accountants' },
  { key: 'viewer', label: 'Viewers' }
];
const OUTCOME: Record<LogRow['outcome'], { text: string; badge: string }> = {
  allowed: { text: 'Exported', badge: 'paid' },
  masked: { text: 'Exported, columns hidden', badge: 'due' },
  approved: { text: 'Exported with approval', badge: 'paid' },
  needs_approval: { text: 'Waiting for approval', badge: 'due' },
  blocked: { text: 'Stopped', badge: 'overdue' }
};
const STATUS: Record<string, string> = { pending: 'Waiting', approved: 'Approved', denied: 'Denied', used: 'Approved and used' };
const fileName = (s: string) => s.replace(/\.(csv|xlsx)$/i, '');

function ExportGuardApp() {
  const account = useAccount();
  const manager = !!account?.isManager;
  const head = (
    <>
      <PageHead title="Export guard" line="Control who can download company data, how much, and which private columns are hidden. Every export is recorded." />
      <SecurityNav />
    </>
  );
  if (!account) return <div className="stack">{head}<SkeletonStats count={4} /></div>;
  return <div className="stack">{head}{manager ? <ManagerView owner={account.role === 'owner'} /> : <MyRequests />}</div>;
}

function MyRequests() {
  const [list, setList] = useState<Mine[] | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(() => {
    setError('');
    rpc<Mine[]>('public', 'export_guard_my_requests').then(setList).catch((e) => setError(e.message || 'Your requests did not load.'));
  }, []);
  useEffect(() => { load(); }, [load]);
  if (error) return <ErrorNotice title="Your export requests didn't load" message={error} onRetry={load} />;
  if (!list) return <Skeleton height={160} />;
  return (
    <section className="card stack" aria-labelledby="my-requests">
      <h2 id="my-requests">Your export requests</h2>
      <p className="muted">When an export is over your company’s limit, you can ask the owner. Once it is approved, run the same export again within 24 hours.</p>
      {list.length === 0 ? <EmptyState icon="inbox" title="No requests" line="Requests you send to the owner show up here." compact /> : (
        <div className="table-wrap"><table>
          <thead><tr><th>Asked</th><th>Export</th><th>Rows</th><th>Answer</th><th>Note</th></tr></thead>
          <tbody>{list.map((r) => (
            <tr key={r.id}><td>{formatDate(r.at)}</td><td>{fileName(r.source)}</td><td>{r.rows.toLocaleString()}</td>
              <td>{STATUS[r.status] || r.status}</td><td className="muted">{r.note || '-'}</td></tr>
          ))}</tbody>
        </table></div>
      )}
    </section>
  );
}

function ManagerView({ owner }: { owner: boolean }) {
  const [data, setData] = useState<Overview | null>(null);
  const [draft, setDraft] = useState<ExportRules>(DEFAULT_RULES);
  const [error, setError] = useState('');
  const [tryRows, setTryRows] = useState(1000);
  const { busy, run } = useSubmit();

  const load = useCallback(() => {
    setError('');
    return rpc<Overview>('public', 'export_guard_overview', { p_limit: 200 })
      .then((d) => { setData(d); setDraft({ ...DEFAULT_RULES, ...d.rules }); })
      .catch((e) => setError(e.message || 'The export guard did not load.'));
  }, []);
  useEffect(() => { load(); }, [load]);

  const toggleIn = (key: 'export_roles' | 'unmasked_roles', role: string) =>
    setDraft((d) => ({ ...d, [key]: d[key].includes(role) ? d[key].filter((r) => r !== role) : [...d[key], role] }));
  const toggleKind = (kind: SensitiveKind) =>
    setDraft((d) => ({ ...d, sensitive_kinds: d.sensitive_kinds.includes(kind) ? d.sensitive_kinds.filter((k) => k !== kind) : [...d.sensitive_kinds, kind] }));
  const limit = (v: string) => (v.trim() === '' ? null : Math.max(1, Math.floor(Number(v)) || 1));

  const save = () => run(async () => {
    try {
      const saved = await rpc<ExportRules>('public', 'export_guard_settings_save', {
        p_export_roles: draft.export_roles, p_max_rows_per_export: draft.max_rows_per_export, p_max_rows_per_day: draft.max_rows_per_day,
        p_over_limit: draft.over_limit, p_sensitive_kinds: draft.sensitive_kinds, p_unmasked_roles: draft.unmasked_roles, p_watermark: draft.watermark
      });
      setDraft({ ...DEFAULT_RULES, ...saved });
      toast.success('Export rules saved');
      load();
    } catch (err: any) { toast.error('Could not save the rules', { detail: err.message }); }
  });

  const decide = (id: string, approve: boolean) => run(async () => {
    try {
      await rpc('public', 'export_guard_decide', { p_request: id, p_approve: approve, p_note: null });
      toast.success(approve ? 'Export approved' : 'Export denied', { detail: approve ? 'They can run the export again within 24 hours.' : undefined });
      load();
    } catch (err: any) { toast.error('Could not answer the request', { detail: err.message }); }
  });

  if (error && !data) return <ErrorNotice title="The export guard didn't load" message={error} onRetry={load} />;
  if (!data) return <div role="status" aria-label="Loading export guard"><SkeletonStats count={4} /><Skeleton height={200} /></div>;

  const c = data.counts;
  const example = limitVerdict(draft, 'accountant', tryRows, 0);
  return (
    <>
      <div className="stats">
        <div className="card"><div className="stat-label">Exports, last 30 days</div><div className="stat-value">{c.exports_30d}</div></div>
        <div className="card"><div className="stat-label">Rows exported, last 30 days</div><div className="stat-value">{Number(c.rows_30d).toLocaleString()}</div></div>
        <div className="card"><div className="stat-label">Exports with hidden columns</div><div className="stat-value">{c.masked_30d}</div></div>
        <div className="card"><div className="stat-label">Stopped or waiting</div><div className="stat-value">{c.stopped_30d}</div></div>
      </div>

      <section className="card stack" aria-labelledby="eg-pending">
        <h2 id="eg-pending">Waiting for approval</h2>
        {data.pending.length === 0 ? <EmptyState icon="inbox" title="Nothing waiting" line="When someone asks to export more than your limits allow, the request shows up here." compact /> : (
          <div className="table-wrap"><table>
            <thead><tr><th>Asked</th><th>Who</th><th>Export</th><th>Rows</th><th>Columns</th><th></th></tr></thead>
            <tbody>{data.pending.map((p) => (
              <tr key={p.id}>
                <td>{formatDate(p.at)}</td><td>{p.by || '-'}</td><td>{fileName(p.source)} ({p.format})</td><td>{p.rows.toLocaleString()}</td>
                <td className="muted">{p.columns.slice(0, 8).join(', ')}{p.columns.length > 8 ? ` and ${p.columns.length - 8} more` : ''}{p.reason ? <div>Reason: {p.reason}</div> : null}</td>
                <td style={{ whiteSpace: 'nowrap' }}>
                  {owner && !p.mine ? (
                    <>
                      <button type="button" className="btn small primary" disabled={busy} onClick={() => decide(p.id, true)}>Approve</button>{' '}
                      <button type="button" className="btn small ghost" disabled={busy} onClick={() => decide(p.id, false)}>Deny</button>
                    </>
                  ) : <span className="muted">{p.mine ? 'Your own request' : 'Owner answers'}</span>}
                </td>
              </tr>
            ))}</tbody>
          </table></div>
        )}
      </section>

      <section className="card stack" aria-labelledby="eg-rules">
        <h2 id="eg-rules">Rules for your company</h2>
        {!owner && <p className="muted">Only the owner can change these rules.</p>}
        <fieldset className="stack" disabled={!owner || busy} style={{ border: 0, padding: 0, margin: 0 }}>
          <div>
            <strong>Who may export</strong>
            <p className="muted" style={{ margin: '4px 0' }}>Owners can always export.</p>
            <div style={{ display: 'flex', gap: 16, flexWrap: 'wrap' }}>
              {ROLES.map((r) => (
                <label key={r.key} style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
                  <input type="checkbox" checked={draft.export_roles.includes(r.key)} onChange={() => toggleIn('export_roles', r.key)} /> {r.label}
                </label>
              ))}
            </div>
          </div>
          <div style={{ display: 'flex', gap: 16, flexWrap: 'wrap' }}>
            <label className="stack" style={{ gap: 4 }}>
              <span>Most rows in one export</span>
              <input type="number" min={1} placeholder="No limit" value={draft.max_rows_per_export ?? ''} onChange={(e) => setDraft({ ...draft, max_rows_per_export: limit(e.target.value) })} />
            </label>
            <label className="stack" style={{ gap: 4 }}>
              <span>Most rows per person per day</span>
              <input type="number" min={1} placeholder="No limit" value={draft.max_rows_per_day ?? ''} onChange={(e) => setDraft({ ...draft, max_rows_per_day: limit(e.target.value) })} />
            </label>
            <label className="stack" style={{ gap: 4 }}>
              <span>Over a limit</span>
              <select value={draft.over_limit} onChange={(e) => setDraft({ ...draft, over_limit: e.target.value as ExportRules['over_limit'] })}>
                <option value="approve">Ask the owner to approve</option>
                <option value="block">Stop the export</option>
              </select>
            </label>
          </div>
          <p className="muted" style={{ margin: 0 }}>
            Try it: an accountant exporting{' '}
            <input type="number" min={1} aria-label="Rows to try" value={tryRows} onChange={(e) => setTryRows(Math.max(1, Number(e.target.value) || 1))} style={{ width: 90 }} />{' '}
            rows would be {example.decision === 'allow' ? 'allowed' : example.decision === 'block' ? 'stopped' : 'sent to the owner for approval'}
            {example.reason ? ` (${example.reason})` : ''}.
          </p>
          <div>
            <strong>Hide these columns in exports</strong>
            <p className="muted" style={{ margin: '4px 0' }}>Columns are found by their name and by what is in them. Hidden cells show [hidden] in the file.</p>
            <div style={{ display: 'flex', gap: 16, flexWrap: 'wrap' }}>
              {SENSITIVE_KINDS.map((k) => (
                <label key={k.kind} style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
                  <input type="checkbox" checked={draft.sensitive_kinds.includes(k.kind)} onChange={() => toggleKind(k.kind)} /> {k.label}
                </label>
              ))}
            </div>
          </div>
          <div>
            <strong>Who still sees hidden columns</strong>
            <p className="muted" style={{ margin: '4px 0' }}>Owners always do.</p>
            <div style={{ display: 'flex', gap: 16, flexWrap: 'wrap' }}>
              {ROLES.map((r) => (
                <label key={r.key} style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
                  <input type="checkbox" checked={draft.unmasked_roles.includes(r.key)} onChange={() => toggleIn('unmasked_roles', r.key)} /> {r.label}
                </label>
              ))}
            </div>
          </div>
          <label style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
            <input type="checkbox" checked={draft.watermark} onChange={(e) => setDraft({ ...draft, watermark: e.target.checked })} />
            Add a line to every CSV and Excel file saying who exported it and when
          </label>
          {owner && <div><button type="button" className="btn primary" onClick={save} disabled={busy}>Save rules</button></div>}
        </fieldset>
        {data.rules.updated_at && <p className="muted">Last changed {formatDate(data.rules.updated_at)}.</p>}
      </section>

      <section className="card stack" aria-labelledby="eg-log">
        <h2 id="eg-log">Recent exports</h2>
        <p className="muted">Every CSV and Excel download made in the app, and every export that was stopped. This list cannot be edited.</p>
        {data.log.length === 0 ? <EmptyState icon="download" title="No exports yet" line="Exports show up here as soon as someone downloads a list or report." compact /> : (
          <div className="table-wrap"><table>
            <thead><tr><th>When</th><th>Who</th><th>Export</th><th>Rows</th><th>Columns</th><th>Result</th></tr></thead>
            <tbody>{data.log.map((l) => (
              <tr key={l.id}>
                <td>{formatDate(l.at)}</td>
                <td>{l.by || '-'}{l.role ? <div className="muted">{l.role}</div> : null}</td>
                <td>{fileName(l.source)} ({l.format})</td>
                <td>{l.rows.toLocaleString()}</td>
                <td className="muted">{l.column_count ? `${l.column_count} column${l.column_count === 1 ? '' : 's'}` : '-'}{l.masked.length ? <div>Hidden: {l.masked.join(', ')}</div> : null}</td>
                <td><span className={`badge ${OUTCOME[l.outcome].badge}`}>{OUTCOME[l.outcome].text}</span>{l.reason ? <div className="muted">{l.reason}</div> : null}</td>
              </tr>
            ))}</tbody>
          </table></div>
        )}
      </section>

      {data.answered.length > 0 && (
        <section className="card stack" aria-labelledby="eg-answered">
          <h2 id="eg-answered">Answered requests</h2>
          <div className="table-wrap"><table>
            <thead><tr><th>Answered</th><th>Who asked</th><th>Export</th><th>Rows</th><th>Answer</th></tr></thead>
            <tbody>{data.answered.map((a) => (
              <tr key={a.id}><td>{a.decided_at ? formatDate(a.decided_at) : '-'}</td><td>{a.by || '-'}</td><td>{fileName(a.source)}</td>
                <td>{a.rows.toLocaleString()}</td><td>{STATUS[a.status] || a.status}{a.note ? <div className="muted">{a.note}</div> : null}</td></tr>
            ))}</tbody>
          </table></div>
        </section>
      )}
    </>
  );
}
