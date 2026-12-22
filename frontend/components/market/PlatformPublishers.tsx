import { useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { formatDate } from '@/lib/api';
import { AdminPublisher, PUBLISHER_STATUS, PublishersOverview, Statement, marketAdmin, money } from '@/lib/marketplace';
import useSubmit from '@/lib/useSubmit';

// Platform admin → Marketplace → Publishers (migration 3141). The publisher terms (written here, versioned), outside
// companies that applied to publish, the platform's share for each (set on approval; there is no default), and monthly
// statements of what their licences accrued. Charging is off: statements are figures, nothing is charged or paid out.
const BADGE = { applied: 'pending', approved: 'active', rejected: 'rejected', suspended: 'archived' } as const;

export default function PlatformPublishers({ onChanged }: { onChanged: () => void }) {
  const [data, setData] = useState<PublishersOverview | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(() => marketAdmin.publishers().then((d) => { setData(d); setError(''); }).catch((e) => setError(e.message)), []);
  useEffect(() => { load(); }, [load]);
  const changed = () => { load(); onChanged(); };
  return (
    <details className="card">
      <summary><strong>Publishers</strong>{data ? <span className="muted small"> · {data.publishers.filter((p) => p.status === 'applied').length} waiting · {data.publishers.length} in all</span> : null}</summary>
      {error ? <ErrorNotice message={error} onRetry={load} /> : !data ? <SkeletonTable rows={3} /> : (
        <div className="stack" style={{ marginTop: 8 }}>
          <p className="muted small" style={{ margin: 0 }}>
            Outside companies publish packages and agents after accepting the terms below. Every version still goes through the platform review.
            {data.charging_live ? '' : ' Platform charging is off: licences and statements are figures only. Nothing is charged to companies or paid to publishers.'}
          </p>
          <TermsForm terms={data.terms} onDone={changed} />
          {data.publishers.length === 0
            ? <p className="muted small" style={{ margin: 0 }}>No company has applied yet.</p>
            : data.publishers.map((p) => <PublisherRow key={p.id} p={p} onDone={changed} />)}
        </div>
      )}
    </details>
  );
}

function TermsForm({ terms, onDone }: { terms: PublishersOverview['terms']; onDone: () => void }) {
  const [body, setBody] = useState(terms?.body || '');
  const { busy, run } = useSubmit();
  const save = () => run(async () => {
    if (!(await confirmDialog(terms ? 'Publish these as new terms? Every publisher has to accept them before changing items again.' : 'Publish these terms? Companies can then apply to publish.', { confirmLabel: 'Publish terms' }))) return;
    try { const r = await marketAdmin.publishTerms(body); toast.success(`Terms version ${r.version} published`); onDone(); }
    catch (err: any) { toast.error(err.message); }
  });
  return (
    <div className="stack">
      <strong className="small">{terms ? `Publisher terms, version ${terms.version} (${formatDate(terms.published_at)})` : 'Publisher terms: none yet, so nobody can apply'}</strong>
      <textarea rows={6} maxLength={20000} value={body} aria-label="Publisher terms" placeholder="What publishers agree to: review notes, support, accuracy, the platform share, how statements work."
        onChange={(e) => setBody(e.target.value)} />
      <div className="actions"><button type="button" disabled={busy || body.trim().length < 50 || body === terms?.body} onClick={save}>{terms ? 'Publish as a new version' : 'Publish terms'}</button></div>
    </div>
  );
}

function PublisherRow({ p, onDone }: { p: AdminPublisher; onDone: () => void }) {
  const [share, setShare] = useState(p.share_pct != null ? String(p.share_pct) : '');
  const [note, setNote] = useState('');
  const [month, setMonth] = useState('');
  const { busy, run } = useSubmit();
  const decide = (status: 'approved' | 'rejected' | 'suspended') => run(async () => {
    try {
      await marketAdmin.decide(p.id, status, share.trim() === '' ? null : Number(share), note);
      toast.success(status === 'approved' ? 'Approved' : status === 'rejected' ? 'Not approved' : 'Suspended: its items are no longer offered');
      setNote(''); onDone();
    } catch (err: any) { toast.error(err.message); }
  });
  const build = () => run(async () => {
    try { await marketAdmin.buildStatement(p.id, `${month}-01`); toast.success('Statement built'); onDone(); }
    catch (err: any) { toast.error(err.message); }
  });
  return (
    <div style={{ borderTop: '1px solid var(--border, #e5e7eb)', paddingTop: 10 }} className="stack">
      <div>
        <strong>{p.name}</strong> <span className={`badge ${BADGE[p.status]}`}>{PUBLISHER_STATUS[p.status]}</span>
        <div className="muted small">
          Company: {p.company} · applied {formatDate(p.created_at)} · terms v{p.terms_version}{p.terms_current ? '' : ' (not the current terms)'}
          · {p.items} {p.items === 1 ? 'item' : 'items'} · {p.open_licences} open {p.open_licences === 1 ? 'licence' : 'licences'}
          {p.share_pct != null ? ` · platform share ${p.share_pct}%` : ''}
        </div>
        {p.note && <div className="muted small">Note: {p.note}</div>}
      </div>
      <div className="row" style={{ gap: 8, flexWrap: 'wrap', alignItems: 'end' }}>
        <label className="small">Platform share %<input type="number" min={0} max={100} step="0.01" value={share} onChange={(e) => setShare(e.target.value)} style={{ width: 100 }} /></label>
        <label className="small" style={{ flex: 1, minWidth: 200 }}>Note for the publisher (needed to reject or suspend)<input value={note} maxLength={1000} onChange={(e) => setNote(e.target.value)} /></label>
        <div className="actions">
          {p.status !== 'approved' && p.status !== 'rejected' && <button type="button" className="primary" disabled={busy || share.trim() === ''} onClick={() => decide('approved')}>Approve</button>}
          {p.status === 'applied' && <button type="button" disabled={busy || !note.trim()} onClick={() => decide('rejected')}>Reject</button>}
          {p.status === 'approved' && <button type="button" disabled={busy || share.trim() === ''} onClick={() => decide('approved')}>Save share</button>}
          {p.status === 'approved' && <button type="button" disabled={busy || !note.trim()} onClick={() => decide('suspended')}>Suspend</button>}
        </div>
      </div>
      {p.share_pct != null && (
        <div className="row" style={{ gap: 8, alignItems: 'end', flexWrap: 'wrap' }}>
          <label className="small">Statement for month<input type="month" value={month} onChange={(e) => setMonth(e.target.value)} /></label>
          <button type="button" className="ghost" disabled={busy || !month} onClick={build}>Build statement</button>
        </div>
      )}
      {p.statements.map((s) => <StatementView key={s.id} s={s} admin onDone={onDone} />)}
    </div>
  );
}

export function StatementView({ s, admin, onDone }: { s: Statement; admin?: boolean; onDone?: () => void }) {
  const { busy, run } = useSubmit();
  const finalise = () => run(async () => {
    if (!(await confirmDialog('Make this statement final? It can no longer be rebuilt.', { confirmLabel: 'Make final' }))) return;
    try { await marketAdmin.finaliseStatement(s.id); toast.success('Statement is final'); onDone?.(); }
    catch (err: any) { toast.error(err.message); }
  });
  const label = new Date(`${s.month}T00:00:00Z`).toLocaleDateString('en', { month: 'long', year: 'numeric', timeZone: 'UTC' });
  return (
    <details>
      <summary className="small">
        {label} · <span className={`badge ${s.status === 'final' ? 'active' : 'draft'}`}>{s.status === 'final' ? 'Final' : 'Draft'}</span>
        {' · '}{s.totals.length === 0 ? 'nothing accrued' : s.totals.map((t) => `${money(t.gross, t.currency)} gross`).join(', ')} · not charged
      </summary>
      <div className="stack" style={{ marginTop: 6 }}>
        {s.totals.length > 0 && (
          <div className="table-wrap"><table>
            <thead><tr><th>Currency</th><th>Gross</th><th>Platform share ({s.share_pct}%)</th><th>Publisher</th></tr></thead>
            <tbody>{s.totals.map((t) => <tr key={t.currency}><td>{t.currency}</td><td>{money(t.gross, t.currency)}</td><td>{money(t.platform, t.currency)}</td><td>{money(t.publisher, t.currency)}</td></tr>)}</tbody>
          </table></div>
        )}
        {s.lines.length > 0 && (
          <div className="table-wrap"><table>
            <thead><tr><th>Company</th><th>Item</th><th>Licence</th><th>Billable</th><th>Amount</th><th>Usage</th></tr></thead>
            <tbody>{s.lines.map((l) => (
              <tr key={l.licence_id}>
                <td className="small">{l.company}</td><td className="small">{l.item} v{l.version}</td>
                <td className="small">{money(l.price, l.currency)} {l.kind === 'per_month' ? 'a month' : 'once'}</td>
                <td className="small">{l.kind === 'per_month' ? `${l.billable_days} days` : l.amount > 0 ? 'Trial ended this month' : 'Not this month'}</td>
                <td className="small">{money(l.amount, l.currency)}</td>
                <td className="small">{l.usage.records != null ? `${l.usage.records} records now` : `${l.usage.runs ?? 0} runs`}</td>
              </tr>
            ))}</tbody>
          </table></div>
        )}
        <p className="muted small" style={{ margin: 0 }}>Monthly licences count the share of the month after the free days and before they ended; one-off licences count in the month their free days ended. Platform charging is off: nothing here was charged or paid.</p>
        {admin && s.status === 'draft' && <div className="actions"><button type="button" disabled={busy} onClick={finalise}>Make final</button></div>}
      </div>
    </details>
  );
}
