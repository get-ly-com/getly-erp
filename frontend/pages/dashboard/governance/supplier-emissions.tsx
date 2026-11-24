import ErrorNotice from '@/components/ErrorNotice';
import Link from 'next/link';
import { FormEvent, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { Card, GovPage, Loading, Pill, Stat, co2, num, useRpc } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Ask suppliers for their real emissions instead of estimating from what you spent with them.
// Each request has a private link (/emissions/<token>) the supplier fills in without an account.
// A submitted or accepted answer replaces the spend-based estimate for that supplier over its period.

export default function SupplierEmissions() {
  return <AppShell><SupplierEmissionsApp /></AppShell>;
}

type Request = {
  id: string; vendor_id: string; vendor: string; contact_email: string | null; period_from: string; period_to: string; token: string;
  status: 'sent' | 'submitted' | 'accepted' | 'rejected' | 'cancelled'; message: string | null;
  scope1_t: number | null; scope2_t: number | null; scope3_t: number | null; method: string | null; share_pct: number | null;
  evidence_url: string | null; evidence_note: string | null; respondent: string | null; submitted_at: string | null;
  review_note: string | null; counted_kg: number | null; spend_kg: number;
};
type Data = { requests: Request[]; vendors: { id: string; name: string; email: string | null }[] };

const TITLE = 'Supplier emissions';
const LINE = 'Ask your suppliers for their real carbon figures. Their answers replace the estimate worked out from what you spent with them.';
const STATUS: Record<Request['status'], [Parameters<typeof Pill>[0]['tone'], string]> = {
  sent: ['info', 'Waiting for supplier'], submitted: ['warn', 'Answered, to check'], accepted: ['good', 'Accepted'],
  rejected: ['bad', 'Sent back'], cancelled: ['muted', 'Cancelled']
};
const METHODS: Record<string, string> = {
  supplier_specific: 'Measured by the supplier (meters, fuel records)', hybrid: 'Partly measured, partly estimated',
  average_data: 'Industry averages for the products', spend_based: 'Estimated from spend', other: 'Other'
};

const linkFor = (token: string) => (typeof window === 'undefined' ? '' : `${window.location.origin}/emissions/${token}`);

function SupplierEmissionsApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const { data, error, reload } = useRpc<Data>('emission_requests');
  const [adding, setAdding] = useState(false);
  const [review, setReview] = useState<Request | null>(null);

  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;

  const counted = data.requests.filter((r) => r.counted_kg !== null);
  const copy = async (r: Request) => {
    try {
      await navigator.clipboard.writeText(linkFor(r.token));
      toast.success('Link copied', { detail: `Send it to ${r.contact_email || r.vendor}. No email is sent from here.` });
    } catch {
      window.prompt('Copy this link', linkFor(r.token));
    }
  };

  return (
    <GovPage title={TITLE} line={LINE} actions={<>
      <Link className="button" href="/dashboard/governance/carbon">Back to Carbon</Link>
      {canEdit && <button className="primary" onClick={() => setAdding(true)}>Ask a supplier</button>}
    </>}>
      <div className="stats">
        <Stat label="Requests" value={num(data.requests.filter((r) => r.status !== 'cancelled').length)} note={`${num(data.requests.filter((r) => r.status === 'sent').length)} waiting`} />
        <Stat label="Counted in Scope 3" value={co2(counted.reduce((n, r) => n + Number(r.counted_kg || 0), 0))} note={`From ${num(counted.length)} supplier answers`} />
        <Stat label="Spend estimate replaced" value={co2(counted.reduce((n, r) => n + Number(r.spend_kg || 0), 0))} note={`What the same bills gave before`} />
      </div>

      {data.requests.length === 0 ? (
        <div className="card">
          <EmptyState icon="info" title="No requests yet" line="Start with your biggest suppliers by spend. They fill in a short form from a private link, no account needed."
            action={canEdit ? { label: 'Ask a supplier', onClick: () => setAdding(true) } : undefined} />
        </div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Supplier</th><th>Period</th><th>Status</th><th className="num">Their answer</th><th className="num">Spend estimate</th><th /></tr></thead>
            <tbody>
              {data.requests.map((r) => {
                const total = r.scope1_t === null && r.scope2_t === null && r.scope3_t === null ? null
                  : (Number(r.scope1_t || 0) + Number(r.scope2_t || 0) + Number(r.scope3_t || 0)) * 1000 * Number(r.share_pct || 100) / 100;
                return (
                  <tr key={r.id}>
                    <td><strong>{r.vendor}</strong>{r.contact_email && <div className="muted small">{r.contact_email}</div>}</td>
                    <td>{formatDate(r.period_from)} to {formatDate(r.period_to)}</td>
                    <td><Pill tone={STATUS[r.status][0]}>{STATUS[r.status][1]}</Pill>{r.submitted_at && <div className="muted small">Answered {formatDate(r.submitted_at)}</div>}</td>
                    <td className="num">{total === null ? '—' : co2(total)}{r.share_pct && Number(r.share_pct) !== 100 ? <div className="muted small">{num(r.share_pct, 2)}% share</div> : null}</td>
                    <td className="num">{co2(r.spend_kg)}{r.counted_kg !== null && <div className="muted small">replaced</div>}</td>
                    <td>
                      <div className="row-actions">
                        {r.status !== 'cancelled' && r.status !== 'accepted' && <button className="small" onClick={() => copy(r)}>Copy link</button>}
                        {canEdit && <button className="small" onClick={() => setReview(r)}>{r.status === 'submitted' ? 'Check' : 'Open'}</button>}
                      </div>
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}

      <Card title="How this is counted">
        <p className="muted small" style={{ margin: 0 }}>
          The supplier gives tonnes of CO2 equivalent for the period, by scope, and the share that relates to you (for example your share of their sales).
          We spread that evenly over the months of the period and count it in your Scope 3. Bills from that supplier dated inside the period are then left out of the
          spend-based estimate, so nothing is counted twice. Answers you send back are not counted.
        </p>
      </Card>

      {adding && <AskForm vendors={data.vendors} onClose={() => setAdding(false)} onSaved={reload} />}
      {review && <ReviewForm request={review} onClose={() => setReview(null)} onSaved={reload} />}
    </GovPage>
  );
}

function AskForm({ vendors, onClose, onSaved }: { vendors: Data['vendors']; onClose: () => void; onSaved: () => void }) {
  const year = new Date().getFullYear() - 1;
  const [form, setForm] = useState({ vendor_id: vendors[0]?.id || '', contact_email: vendors[0]?.email || '', period_from: `${year}-01-01`, period_to: `${year}-12-31`, message: '' });
  const [error, setError] = useState('');
  const [link, setLink] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string, value: string) => setForm((f) => ({ ...f, [key]: value }));

  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        const result = await rpc<{ token: string }>('grc', 'save_emission_request', { p_data: form });
        setLink(linkFor(result.token));
        await onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };

  if (link) {
    return (
      <Modal title="Request ready" onClose={onClose}>
        <p>Send this private link to the supplier. Anyone with it can answer, so share it only with them.</p>
        <input readOnly aria-label="Private link for the supplier" value={link} onFocus={(e) => e.target.select()} style={{ width: '100%' }} />
        <div className="form-actions">
          <button className="primary" onClick={() => navigator.clipboard.writeText(link).then(() => toast.success('Link copied')).catch(() => undefined)}>Copy link</button>
          <button onClick={onClose}>Done</button>
        </div>
      </Modal>
    );
  }

  return (
    <Modal title="Ask a supplier for its emissions" onClose={onClose}>
      {vendors.length === 0 ? <p className="muted">Add the supplier in Accounting first, as a vendor.</p> : (
        <form onSubmit={submit}>
          <div className="form-grid">
            <label>Supplier
              <select required value={form.vendor_id} onChange={(e) => { const v = vendors.find((x) => x.id === e.target.value); setForm((f) => ({ ...f, vendor_id: e.target.value, contact_email: v?.email || f.contact_email })); }}>
                {vendors.map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}
              </select>
            </label>
            <label>Their email<input type="email" maxLength={254} value={form.contact_email} onChange={(e) => set('contact_email', e.target.value)} placeholder="For your records" /></label>
            <label>Period from<input required type="date" value={form.period_from} onChange={(e) => set('period_from', e.target.value)} /></label>
            <label>Period to<input required type="date" value={form.period_to} onChange={(e) => set('period_to', e.target.value)} /></label>
            <label style={{ gridColumn: '1 / -1' }}>Message to the supplier
              <textarea rows={3} maxLength={2000} value={form.message} onChange={(e) => set('message', e.target.value)} placeholder="e.g. we are measuring our carbon footprint and would like your figures for last year." />
            </label>
          </div>
          {error && <ErrorNotice message={error} />}
          <div className="form-actions">
            <button className="primary" disabled={busy}>Make the link</button>
            <button type="button" onClick={onClose}>Cancel</button>
          </div>
        </form>
      )}
    </Modal>
  );
}

function ReviewForm({ request: r, onClose, onSaved }: { request: Request; onClose: () => void; onSaved: () => void }) {
  const [note, setNote] = useState(r.review_note || '');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const decide = (status: string) => run(async () => {
    try {
      await rpc('grc', 'review_emission_request', { p_id: r.id, p_status: status, p_note: note });
      toast.success({ accepted: 'Answer accepted', rejected: 'Sent back to the supplier', cancelled: 'Request cancelled', sent: 'Reopened' }[status] || 'Saved');
      await onSaved();
      onClose();
    } catch (err: any) { setError(err.message); }
  });
  const answered = !!r.submitted_at;
  return (
    <Modal title={r.vendor} onClose={onClose}>
      <div className="stack">
        <p className="muted" style={{ margin: 0 }}>{formatDate(r.period_from)} to {formatDate(r.period_to)} · <Pill tone={STATUS[r.status][0]}>{STATUS[r.status][1]}</Pill></p>
        {answered ? (
          <div className="table-wrap">
            <table>
              <tbody>
                <tr><td>Scope 1</td><td className="num">{r.scope1_t === null ? '—' : `${num(r.scope1_t, 3)} t`}</td></tr>
                <tr><td>Scope 2</td><td className="num">{r.scope2_t === null ? '—' : `${num(r.scope2_t, 3)} t`}</td></tr>
                <tr><td>Scope 3</td><td className="num">{r.scope3_t === null ? '—' : `${num(r.scope3_t, 3)} t`}</td></tr>
                <tr><td>Your share</td><td className="num">{num(r.share_pct || 100, 2)}%</td></tr>
                <tr><td>How it was worked out</td><td>{METHODS[r.method || ''] || '—'}</td></tr>
                {r.respondent && <tr><td>Answered by</td><td>{r.respondent}</td></tr>}
                {r.evidence_url && <tr><td>Evidence</td><td><a href={r.evidence_url} target="_blank" rel="noopener noreferrer">{r.evidence_url}</a></td></tr>}
                {r.evidence_note && <tr><td>Notes</td><td>{r.evidence_note}</td></tr>}
              </tbody>
            </table>
          </div>
        ) : <p className="muted">The supplier hasn&apos;t answered yet.</p>}
        <label>Your note{answered ? ' (shown to the supplier if you send it back)' : ''}
          <textarea rows={2} maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)} />
        </label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {answered && r.status !== 'accepted' && <button className="primary" disabled={busy} onClick={() => decide('accepted')}>Accept</button>}
          {answered && r.status !== 'rejected' && <button disabled={busy} onClick={() => decide('rejected')}>Send back</button>}
          {r.status === 'accepted' && <button disabled={busy} onClick={() => decide('sent')}>Reopen for changes</button>}
          {r.status !== 'cancelled' && <button className="danger" disabled={busy} onClick={() => decide('cancelled')}>Cancel request</button>}
          <button type="button" onClick={onClose}>Close</button>
        </div>
      </div>
    </Modal>
  );
}
