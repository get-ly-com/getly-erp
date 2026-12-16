import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

type Notice = { id: string; own: boolean; country: string; tax_name: string; old_rate: number | null; new_rate: number; effective_from: string;
  source: string | null; status: 'coming' | 'due' | 'applied' | 'dismissed'; days_to_go: number; has_rate: boolean; why: string };
type Gap = { country: string; standard: number; why: string };
type Updates = { countries: string[]; notices: Notice[]; gaps: Gap[] };

const STATUS: Record<Notice['status'], string> = { coming: 'Coming', due: 'In force', applied: 'Added', dismissed: 'Not relevant' };

export default function TaxRateUpdates() {
  return <AppShell><RateUpdates /></AppShell>;
}

function RateUpdates() {
  const [data, setData] = useState<Updates | null>(null);
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const canEdit = useAccount()?.canEdit;
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      setData(await rpc<Updates>('accounting', 'tax_rate_updates'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const decide = async (n: Notice, action: 'apply' | 'dismiss') => {
    const message = action === 'apply'
      ? `Add a new ${n.new_rate}% ${n.tax_name} rate? Your old rates stay as they are, so sent invoices keep their tax.`
      : `Mark the ${n.country} ${n.tax_name} change as not relevant?`;
    if (!(await confirmDialog(message))) return;
    run(async () => {
      try {
        await rpc('accounting', 'tax_rate_notice_decide', { p_notice: n.id, p_action: action });
        toast.success(action === 'apply' ? 'New tax rate added. Point your items at it in Tax.' : 'Marked as not relevant');
        load();
      } catch (err: any) {
        toast.error(err.message);
      }
    });
  };

  const open = data?.notices.filter((n) => n.status === 'due' || n.status === 'coming') ?? [];
  const done = data?.notices.filter((n) => n.status === 'applied' || n.status === 'dismissed') ?? [];

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Tax rate updates" line={`Rate changes for the countries you work in${data && data.countries.length ? ` (${data.countries.join(', ')})` : ''}. Add the new rate on the day it starts; old invoices keep the old rate.`}>
        {canEdit && <button onClick={() => setAdding(true)}>Add a change you heard about</button>}
      </PageHead>
      <ErrorNotice message={error} onRetry={load} />
      {!data && !error && <SkeletonTable />}
      {adding && <NoticeForm onClose={() => setAdding(false)} onSaved={() => { setAdding(false); load(); }} />}

      {data && data.gaps.length > 0 && (
        <div className="card">
          <h2>Rates you may be missing</h2>
          <ul>{data.gaps.map((g) => <li key={g.country}>{g.why}</li>)}</ul>
        </div>
      )}

      {data && open.length === 0 && done.length === 0 && (
        <EmptyState tone="done" icon="check" title="No rate changes to act on" line="When a country you work in changes a tax rate, it shows up here with the start date." />
      )}

      {open.length > 0 && <NoticeTable title="To act on" rows={open} canEdit={!!canEdit} busy={busy} onDecide={decide} />}
      {done.length > 0 && <NoticeTable title="Dealt with" rows={done} canEdit={false} busy={busy} onDecide={decide} />}
    </div>
  );
}

function NoticeTable({ title, rows, canEdit, busy, onDecide }: { title: string; rows: Notice[]; canEdit: boolean; busy: boolean;
  onDecide: (n: Notice, action: 'apply' | 'dismiss') => void }) {
  return (
    <div className="card table-wrap">
      <h2>{title}</h2>
      <table>
        <thead><tr><th>Country</th><th>Tax</th><th className="num">Old</th><th className="num">New</th><th>Starts</th><th>Status</th><th>Why?</th><th /></tr></thead>
        <tbody>
          {rows.map((n) => (
            <tr key={n.id}>
              <td>{n.country}</td>
              <td>{n.tax_name}{n.own && <div className="muted">Added by your team</div>}</td>
              <td className="num">{n.old_rate !== null ? `${Number(n.old_rate)}%` : '-'}</td>
              <td className="num"><strong>{Number(n.new_rate)}%</strong></td>
              <td>{formatDate(n.effective_from)}</td>
              <td>{STATUS[n.status]}</td>
              <td className="wrap muted">{n.why}{n.source && <div>Source: {n.source}</div>}</td>
              <td>{canEdit && <>
                {n.status === 'due' && <button type="button" className="small primary" disabled={busy} onClick={() => onDecide(n, 'apply')}>Add new rate</button>}{' '}
                <button type="button" className="small ghost" disabled={busy} onClick={() => onDecide(n, 'dismiss')}>Not relevant</button>
              </>}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function NoticeForm({ onClose, onSaved }: { onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState({ country: '', tax_name: 'VAT', old: '', new: '', effective: '', source: '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const save = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await rpc('accounting', 'tax_rate_notice_add', { p_country: f.country, p_tax_name: f.tax_name, p_old: f.old === '' ? null : Number(f.old),
          p_new: Number(f.new), p_effective: f.effective, p_source: f.source });
        toast.success('Rate change saved');
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <form className="card" onSubmit={save}>
      <h2>Add a rate change</h2>
      <div className="form-grid">
        <label>Country code<input required maxLength={2} value={f.country} onChange={(e) => setF({ ...f, country: e.target.value.toUpperCase() })} /></label>
        <label>Tax<input required maxLength={80} value={f.tax_name} onChange={(e) => setF({ ...f, tax_name: e.target.value })} /></label>
        <label>Old rate %<input type="number" step="any" min={0} max={100} value={f.old} onChange={(e) => setF({ ...f, old: e.target.value })} /></label>
        <label>New rate %<input type="number" step="any" min={0} max={100} required value={f.new} onChange={(e) => setF({ ...f, new: e.target.value })} /></label>
        <label>Starts on<input type="date" required value={f.effective} onChange={(e) => setF({ ...f, effective: e.target.value })} /></label>
        <label>Where you heard it<input maxLength={300} placeholder="e.g. tax office notice or adviser email" value={f.source} onChange={(e) => setF({ ...f, source: e.target.value })} /></label>
      </div>
      <ErrorNotice message={error} />
      <div className="form-actions">
        <button type="button" onClick={onClose}>Cancel</button>
        <button className="primary" disabled={busy}>Save</button>
      </div>
    </form>
  );
}
