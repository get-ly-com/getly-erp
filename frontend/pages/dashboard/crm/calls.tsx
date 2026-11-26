import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import CrmNav from '@/components/CrmNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Stat from '@/components/ui/Stat';
import { CRM_SAVED, formatDate, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function CallsPage() {
  return <AppShell><Calls /></AppShell>;
}

const OUTCOMES: Record<string, string> = {
  connected: 'Talked', voicemail: 'Left a voicemail', no_answer: 'No answer', busy: 'Line busy', wrong_number: 'Wrong number'
};
const OUTCOME_STYLES: Record<string, string> = { connected: 'paid', voicemail: 'sent', no_answer: 'waiting', busy: 'waiting', wrong_number: 'overdue' };

const length = (secs: number) => {
  if (!secs) return '—';
  const m = Math.floor(secs / 60), s = secs % 60;
  return m ? `${m} min${s ? ` ${s} s` : ''}` : `${s} s`;
};

const localNow = () => {
  const now = new Date();
  return toLocal(new Date());
};
const toLocal = (date: Date) => new Date(date.getTime() - date.getTimezoneOffset() * 60000).toISOString().slice(0, 16);

type Data = { can_write: boolean; calls: any[]; contacts: any[]; companies: any[] };

function Calls() {
  const router = useRouter();
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [filters, setFilters] = useState({ direction: '', outcome: '', from: '', to: '', q: '' });
  const [logging, setLogging] = useState<any>(null);

  const [deleting, setDeleting] = useState('');

  const remove = async (call: any) => {
    const name = call.contact || call.company || 'this contact';
    const task = call.task_id && !call.task_done ? ' Its open follow-up task is removed too.' : call.task_id ? ' Its finished follow-up task stays.' : '';
    if (!(await confirmDialog(`Delete this call with ${name}? It is also taken off their timeline.${task} This can't be undone.`))) return;
    setDeleting(call.id);
    try {
      await rpc('crm', 'delete_call', { p_id: call.id });
      toast.success('Call deleted');
      window.dispatchEvent(new Event(CRM_SAVED));
      await load();
    } catch (err: any) {
      toast.error('Could not delete the call', { detail: err.message });
    } finally {
      setDeleting('');
    }
  };

  const load = async () => {
    try {
      setData(await rpc<Data>('crm', 'list_calls', { p_filters: filters }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    const timer = window.setTimeout(load, filters.q ? 300 : 0);
    return () => window.clearTimeout(timer);
  }, [filters]);

  // /dashboard/crm/calls?contact=<id> or ?company=<id> opens the form ready for that person
  useEffect(() => {
    if (!data || logging) return;
    const contact = typeof router.query.contact === 'string' ? router.query.contact : '';
    const company = typeof router.query.company === 'string' ? router.query.company : '';
    if (contact || company) {
      setLogging({ contact_id: contact, company_id: company });
      router.replace('/dashboard/crm/calls', undefined, { shallow: true });
    }
  }, [data, router.query.contact, router.query.company]);

  const calls = data?.calls || [];
  const talked = calls.filter((call) => call.outcome === 'connected');
  const minutes = Math.round(calls.reduce((sum, call) => sum + (call.duration_seconds || 0), 0) / 60);
  const followUps = calls.filter((call) => call.task_id && !call.task_done).length;
  const filtered = Object.values(filters).some(Boolean);
  const set = (field: string, value: string) => setFilters({ ...filters, [field]: value });

  return (
    <div className="stack">
      <CrmNav />
      <div className="page-head">
        <div>
          <h1>Calls</h1>
          <p className="muted">Every call with a contact or company. Each one also shows on their timeline.</p>
        </div>
        {data?.can_write && <button className="primary" onClick={() => setLogging({})}>Log a call</button>}
      </div>

      <ErrorNotice message={error} onRetry={load} />

      {data && calls.length > 0 && (
        <div className="stats">
          <Stat label="Calls shown" value={calls.length} />
          <Stat label="Talked" value={talked.length} note={`${Math.round((talked.length / calls.length) * 100)}% got through`} />
          <Stat label="Time on the phone" value={`${minutes} min`} />
          <Stat label="Follow-ups open" value={followUps} tone={followUps ? 'warn' : undefined} note={followUps ? 'In Activities' : 'Nothing waiting'} />
        </div>
      )}

      <div className="card">
        <div className="form-grid">
          <label>Search<input type="search" placeholder="Name, number or notes" value={filters.q} onChange={(e) => set('q', e.target.value)} /></label>
          <label>Direction
            <select value={filters.direction} onChange={(e) => set('direction', e.target.value)}>
              <option value="">Both</option><option value="outgoing">Outgoing</option><option value="incoming">Incoming</option>
            </select>
          </label>
          <label>How it went
            <select value={filters.outcome} onChange={(e) => set('outcome', e.target.value)}>
              <option value="">Any</option>
              {Object.entries(OUTCOMES).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
            </select>
          </label>
          <label>From<input type="date" value={filters.from} onChange={(e) => set('from', e.target.value)} /></label>
          <label>To<input type="date" value={filters.to} onChange={(e) => set('to', e.target.value)} /></label>
        </div>
        {filtered && <button type="button" className="link" onClick={() => setFilters({ direction: '', outcome: '', from: '', to: '', q: '' })}>Clear filters</button>}
      </div>

      {!data && !error ? <SkeletonTable rows={6} columns={6} /> : data && (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>When</th><th>With</th><th>Direction</th><th>How it went</th><th className="num">Length</th><th>Notes</th><th>Follow-up</th>{data.can_write && <th />}</tr></thead>
            <tbody>
              {calls.length === 0 && (
                <tr><td colSpan={data.can_write ? 8 : 7}>
                  {filtered
                    ? <EmptyState compact icon="search" title="No calls match" line="Try different filters, or clear them to see every call." />
                    : <EmptyState compact icon="phone" title="No calls logged yet" line="Log a call after you hang up so the whole team knows what was said."
                      action={data.can_write ? { label: 'Log a call', onClick: () => setLogging({}) } : undefined} />}
                </td></tr>
              )}
              {calls.map((call) => (
                <tr key={call.id}>
                  <td>{new Date(call.called_at).toLocaleString(undefined, { month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit' })}</td>
                  <td className="wrap">
                    {call.contact_id && call.contact ? <Link href={`/dashboard/crm/contact/${call.contact_id}`}>{call.contact}</Link> : null}
                    {call.contact && call.company ? <span className="muted"> · </span> : null}
                    {call.company_id && call.company ? <Link href={`/dashboard/crm/company/${call.company_id}`}>{call.company}</Link> : null}
                    {call.phone && <div><a href={`tel:${call.phone}`} className="muted">{call.phone}</a></div>}
                  </td>
                  <td>{call.direction === 'incoming' ? 'Incoming' : 'Outgoing'}</td>
                  <td><span className={`badge ${OUTCOME_STYLES[call.outcome] || ''}`}>{OUTCOMES[call.outcome] || call.outcome}</span></td>
                  <td className="num">{length(call.duration_seconds)}</td>
                  <td className="wrap">{call.notes || '—'}</td>
                  <td>{call.follow_up_on ? <>{formatDate(call.follow_up_on)}{call.task_done && <span className="badge paid"> Done</span>}</> : '—'}</td>
                  {data.can_write && (
                    <td className="num">
                      <button type="button" className="ghost small" onClick={() => setLogging({ ...call, editing: true })}>Edit</button>
                      <button type="button" className="ghost small" disabled={deleting === call.id} onClick={() => remove(call)}>{deleting === call.id ? 'Deleting…' : 'Delete'}</button>
                    </td>
                  )}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {logging && data && <CallForm initial={logging} data={data} onClose={() => setLogging(null)} onSaved={load} />}
    </div>
  );
}

function CallForm({ initial, data, onClose, onSaved }: { initial: any; data: Data; onClose: () => void; onSaved: () => Promise<void> }) {
  const startContact = data.contacts.find((c) => c.id === initial.contact_id);
  const startCompany = data.companies.find((c) => c.id === (initial.company_id || startContact?.company_id));
  const editing = !!initial.editing;
  const secs = Number(initial.duration_seconds) || 0;
  const [form, setForm] = useState(editing ? {
    contact_id: initial.contact_id || '', company_id: initial.company_id || '', phone: initial.phone || '',
    direction: initial.direction || 'outgoing', outcome: initial.outcome || 'connected',
    called_at: initial.called_at ? toLocal(new Date(initial.called_at)) : localNow(),
    minutes: secs ? String(Math.floor(secs / 60)) : '', seconds: secs % 60 ? String(secs % 60) : '',
    notes: initial.notes || '', follow_up_on: initial.follow_up_on || ''
  } : {
    contact_id: startContact?.id || '', company_id: startCompany?.id || '',
    phone: startContact?.phone || startCompany?.phone || '',
    direction: 'outgoing', outcome: 'connected', called_at: localNow(), minutes: '', seconds: '', notes: '', follow_up_on: ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (field: string, value: string) => setForm((f) => ({ ...f, [field]: value }));

  const pickContact = (id: string) => {
    const contact = data.contacts.find((c) => c.id === id);
    setForm((f) => ({ ...f, contact_id: id, company_id: contact?.company_id || f.company_id, phone: contact?.phone || f.phone }));
  };
  const pickCompany = (id: string) => {
    const company = data.companies.find((c) => c.id === id);
    setForm((f) => ({ ...f, company_id: id, phone: f.phone || company?.phone || '' }));
  };

  const save = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      if (!form.contact_id && !form.company_id) { setError('Choose who the call was with'); return; }
      const secs = (Number(form.minutes) || 0) * 60 + (Number(form.seconds) || 0);
      try {
        const call = {
          contact_id: form.contact_id, company_id: form.company_id, phone: form.phone, direction: form.direction, outcome: form.outcome,
          called_at: form.called_at ? new Date(form.called_at).toISOString() : '', duration_seconds: secs, notes: form.notes, follow_up_on: form.follow_up_on
        };
        if (editing) {
          await rpc('crm', 'update_call', { p_id: initial.id, p_call: call });
          toast.success('Call updated', { detail: 'The timeline entry was updated too' });
        } else {
          await rpc('crm', 'log_call', { p_call: call });
          toast.success('Call logged', { detail: form.follow_up_on ? `Follow-up added to Activities for ${formatDate(form.follow_up_on)}` : undefined });
        }
        window.dispatchEvent(new Event(CRM_SAVED));
        onClose();
        await onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={editing ? 'Edit call' : 'Log a call'} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <ErrorNotice message={error} />
        <div className="form-grid">
          <label>Contact
            <select value={form.contact_id} onChange={(e) => pickContact(e.target.value)}>
              <option value="">None</option>
              {data.contacts.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
            </select>
          </label>
          <label>Company
            <select value={form.company_id} onChange={(e) => pickCompany(e.target.value)}>
              <option value="">None</option>
              {data.companies.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
            </select>
          </label>
          <label>Phone number<input type="tel" value={form.phone} onChange={(e) => set('phone', e.target.value)} /></label>
          <label>Direction
            <select value={form.direction} onChange={(e) => set('direction', e.target.value)}>
              <option value="outgoing">Outgoing (I called them)</option><option value="incoming">Incoming (they called me)</option>
            </select>
          </label>
          <label>How it went
            <select value={form.outcome} onChange={(e) => set('outcome', e.target.value)}>
              {Object.entries(OUTCOMES).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
            </select>
          </label>
          <label>When<input type="datetime-local" value={form.called_at} onChange={(e) => set('called_at', e.target.value)} /></label>
          <label>Minutes<input type="number" min="0" max="1440" inputMode="numeric" value={form.minutes} onChange={(e) => set('minutes', e.target.value)} /></label>
          <label>Seconds<input type="number" min="0" max="59" inputMode="numeric" value={form.seconds} onChange={(e) => set('seconds', e.target.value)} /></label>
          <label>Follow up on<input type="date" min={editing ? undefined : today()} value={form.follow_up_on} onChange={(e) => set('follow_up_on', e.target.value)} /></label>
        </div>
        <label>Notes<textarea rows={4} placeholder="What was said, what was agreed" value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
        {editing && initial.task_id && initial.task_done && <p className="muted small">The follow-up task for this call is already done, so it stays as it is. A new follow-up date adds a new task.</p>}
        {form.phone && !editing && <p className="muted">Not called yet? <a href={`tel:${form.phone}`}>Call {form.phone}</a></p>}
        <div className="row-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>{busy ? 'Saving…' : editing ? 'Save changes' : 'Log call'}</button>
        </div>
      </form>
    </Modal>
  );
}
