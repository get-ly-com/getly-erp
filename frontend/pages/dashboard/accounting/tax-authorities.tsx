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

type Link = {
  id: string; country: string; authority: string; purpose: string; channel: string; mode: string;
  registration_no: string | null; endpoint_url: string | null; credential_label: string | null; credential_expires: string | null;
  is_active: boolean; note: string | null; last_sent: string | null; last_status: string | null; sent_count: number | null; reasons: string[];
};
type Submission = { id: string; link_id: string; authority: string; country: string; kind: string; period: string | null;
  status: string; reference: string | null; message: string | null; sent_at: string };
type Overview = { links: Link[]; submissions: Submission[] };

const PURPOSES: Record<string, string> = { vat: 'VAT / GST', sales_tax: 'Sales tax', income_tax: 'Income tax', payroll: 'Payroll tax',
  customs: 'Customs', einvoice: 'E-invoicing', other: 'Other' };
const CHANNELS: Record<string, string> = { api: 'Online link', portal: 'Upload on their website', paper: 'Paper' };
const blank = { id: '', country: '', authority: '', purpose: 'vat', channel: 'api', mode: 'test', registration_no: '', endpoint_url: '',
  credential_label: '', credential_expires: '', note: '' };

export default function TaxAuthorities() {
  return <AppShell><Authorities /></AppShell>;
}

function Authorities() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState<typeof blank | null>(null);
  const [logFor, setLogFor] = useState<Link | null>(null);
  const canEdit = useAccount()?.canEdit;

  const load = useCallback(async () => {
    try {
      setData(await rpc<Overview>('accounting', 'tax_authority_overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const remove = async (link: Link) => {
    if (!(await confirmDialog(`Delete the link to ${link.authority}? Its submission history is deleted too.`))) return;
    try {
      await rpc('accounting', 'tax_authority_delete', { p_link: link.id });
      toast.success('Link deleted');
      load();
    } catch (err: any) {
      toast.error(err.message);
    }
  };

  const notReady = data?.links.filter((l) => l.is_active && l.reasons.length > 0) ?? [];

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Tax authorities" line="Every tax office you file with, how you reach it, and a record of everything sent. Keys are never stored here: just say where the key is kept.">
        {canEdit && <button className="primary" onClick={() => setForm({ ...blank })}>Add tax authority</button>}
      </PageHead>
      <ErrorNotice message={error} onRetry={load} />
      {!data && !error && <SkeletonTable />}
      {form && <LinkForm value={form} onClose={() => setForm(null)} onSaved={() => { setForm(null); load(); }} />}
      {logFor && <LogForm link={logFor} onClose={() => setLogFor(null)} onSaved={() => { setLogFor(null); load(); }} />}

      {data && notReady.length > 0 && (
        <div className="card">
          <h2>Needs attention</h2>
          <ul>
            {notReady.map((l) => <li key={l.id}><strong>{l.authority} ({l.country})</strong>: {l.reasons.join('; ')}</li>)}
          </ul>
        </div>
      )}

      {data && data.links.length === 0 && (
        <EmptyState icon="bank" title="No tax authorities yet" line="Add the tax offices you file with, so filings and checks are tracked in one place."
          action={canEdit ? { label: 'Add tax authority', onClick: () => setForm({ ...blank }) } : undefined} />
      )}

      {data && data.links.length > 0 && (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Authority</th><th>For</th><th>How</th><th>Mode</th><th>Last sent</th><th>Ready?</th><th /></tr></thead>
            <tbody>
              {data.links.map((l) => (
                <tr key={l.id}>
                  <td className="wrap"><strong>{l.authority}</strong> <span className="muted">{l.country}</span>
                    {l.registration_no && <div className="muted">Reg. {l.registration_no}</div>}</td>
                  <td>{PURPOSES[l.purpose] ?? l.purpose}</td>
                  <td>{CHANNELS[l.channel] ?? l.channel}</td>
                  <td>{l.mode === 'live' ? 'Live' : 'Test'}</td>
                  <td>{l.last_sent ? <>{formatDate(l.last_sent)} <span className="muted">({l.last_status})</span></> : <span className="muted">Never</span>}</td>
                  <td className="wrap">{l.reasons.length === 0 ? 'Ready' : <span className="muted" title={l.reasons.join('; ')}>{l.reasons[0]}{l.reasons.length > 1 ? ` (+${l.reasons.length - 1})` : ''}</span>}</td>
                  <td>
                    {canEdit && <>
                      <button type="button" className="small" onClick={() => setLogFor(l)}>Record a filing</button>{' '}
                      <button type="button" className="small ghost" onClick={() => setForm({
                        id: l.id, country: l.country, authority: l.authority, purpose: l.purpose, channel: l.channel, mode: l.mode,
                        registration_no: l.registration_no ?? '', endpoint_url: l.endpoint_url ?? '', credential_label: l.credential_label ?? '',
                        credential_expires: l.credential_expires ?? '', note: l.note ?? '' })}>Edit</button>{' '}
                      <button type="button" className="small ghost" onClick={() => remove(l)}>Delete</button>
                    </>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {data && data.submissions.length > 0 && (
        <div className="card table-wrap">
          <h2>Filings and checks sent</h2>
          <table>
            <thead><tr><th>Date</th><th>Authority</th><th>What</th><th>Period</th><th>Result</th><th>Their reference</th><th>Note</th></tr></thead>
            <tbody>
              {data.submissions.map((s) => (
                <tr key={s.id}>
                  <td>{formatDate(s.sent_at)}</td>
                  <td>{s.authority} <span className="muted">{s.country}</span></td>
                  <td>{s.kind}</td>
                  <td>{s.period ?? '-'}</td>
                  <td>{s.status}</td>
                  <td>{s.reference ?? '-'}</td>
                  <td className="wrap">{s.message ?? ''}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}

function LinkForm({ value, onClose, onSaved }: { value: typeof blank; onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState(value);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof blank, v: string) => setF({ ...f, [k]: v });

  const save = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await rpc('accounting', 'tax_authority_save', { p_link: f });
        toast.success('Tax authority saved');
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <form className="card" onSubmit={save}>
      <h2>{f.id ? 'Edit tax authority' : 'Add tax authority'}</h2>
      <div className="form-grid">
        <label>Country code<input required maxLength={2} placeholder="GB" value={f.country} onChange={(e) => set('country', e.target.value.toUpperCase())} /></label>
        <label>Tax office name<input required maxLength={120} placeholder="HMRC" value={f.authority} onChange={(e) => set('authority', e.target.value)} /></label>
        <label>Used for
          <select value={f.purpose} onChange={(e) => set('purpose', e.target.value)}>
            {Object.entries(PURPOSES).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </label>
        <label>How you send
          <select value={f.channel} onChange={(e) => set('channel', e.target.value)}>
            {Object.entries(CHANNELS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </label>
        <label>Mode
          <select value={f.mode} onChange={(e) => set('mode', e.target.value)}>
            <option value="test">Test</option>
            <option value="live">Live</option>
          </select>
        </label>
        <label>Your tax registration number<input maxLength={60} value={f.registration_no} onChange={(e) => set('registration_no', e.target.value)} /></label>
        <label>Web address (https)<input type="url" pattern="https://.*" maxLength={300} value={f.endpoint_url} onChange={(e) => set('endpoint_url', e.target.value)} /></label>
        <label>Where the key is kept<input maxLength={120} placeholder="e.g. Finance vault: HMRC key" value={f.credential_label} onChange={(e) => set('credential_label', e.target.value)} /></label>
        <label>Key expires on<input type="date" value={f.credential_expires} onChange={(e) => set('credential_expires', e.target.value)} /></label>
        <label>Note<input maxLength={500} value={f.note} onChange={(e) => set('note', e.target.value)} /></label>
      </div>
      <p className="muted">Do not paste passwords or keys here. Only write where they are kept.</p>
      <ErrorNotice message={error} />
      <div className="form-actions">
        <button type="button" onClick={onClose}>Cancel</button>
        <button className="primary" disabled={busy}>Save</button>
      </div>
    </form>
  );
}

function LogForm({ link, onClose, onSaved }: { link: Link; onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState({ kind: 'return', period: '', status: 'sent', reference: '', message: '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const save = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await rpc('accounting', 'tax_authority_log', { p_link: link.id, p_kind: f.kind, p_period: f.period, p_status: f.status,
          p_reference: f.reference, p_message: f.message });
        toast.success('Filing recorded');
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <form className="card" onSubmit={save}>
      <h2>Record a filing with {link.authority}</h2>
      <div className="form-grid">
        <label>What was sent
          <select value={f.kind} onChange={(e) => setF({ ...f, kind: e.target.value })}>
            <option value="return">Tax return</option>
            <option value="einvoice">E-invoice</option>
            <option value="check">Number check</option>
            <option value="payment">Payment</option>
            <option value="other">Other</option>
          </select>
        </label>
        <label>Period<input maxLength={40} placeholder="2026 Q4" value={f.period} onChange={(e) => setF({ ...f, period: e.target.value })} /></label>
        <label>Result
          <select value={f.status} onChange={(e) => setF({ ...f, status: e.target.value })}>
            <option value="draft">Draft</option>
            <option value="sent">Sent</option>
            <option value="accepted">Accepted</option>
            <option value="rejected">Rejected</option>
            <option value="failed">Failed to send</option>
          </select>
        </label>
        <label>Their reference<input maxLength={120} value={f.reference} onChange={(e) => setF({ ...f, reference: e.target.value })} /></label>
        <label>Note<input maxLength={1000} value={f.message} onChange={(e) => setF({ ...f, message: e.target.value })} /></label>
      </div>
      <ErrorNotice message={error} />
      <div className="form-actions">
        <button type="button" onClick={onClose}>Cancel</button>
        <button className="primary" disabled={busy}>Save</button>
      </div>
    </form>
  );
}
