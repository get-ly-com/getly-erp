import Link from 'next/link';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import FieldNav from '@/components/FieldNav';
import { GLYPHS, Glyph, useOverview } from '@/components/FieldParts';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import PlanCandidates from '@/components/PlanCandidates';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { api, formatDate, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/field.module.css';

export default function FieldAgreements() {
  return <AppShell><AgreementsApp /></AppShell>;
}

const STATUS: Record<string, [string, string]> = { active: ['active', 'Active'], paused: ['waiting', 'Paused'], ended: ['cancelled', 'Ended'] };
const every = (months: number) => (months === 1 ? 'Every month' : months === 12 ? 'Every year' : months === 3 ? 'Every quarter' : `Every ${months} months`);
// ISO weekdays: 1 = Monday … 7 = Sunday
const WEEKDAYS: [number, string][] = [[1, 'Mon'], [2, 'Tue'], [3, 'Wed'], [4, 'Thu'], [5, 'Fri'], [6, 'Sat'], [7, 'Sun']];
const onDays = (days: number[]) => {
  const list = [...days].sort((a, b) => a - b);
  if (list.length === 7) return 'Every day';
  if (list.join() === '1,2,3,4,5') return 'Mon to Fri';
  if (list.join() === '1,2,3,4,5,6') return 'Mon to Sat';
  return `Every ${list.map((d) => WEEKDAYS[d - 1][1]).join(', ')}`;
};
const howOften = (row: any) => (row.visit_days?.length ? onDays(row.visit_days) : every(row.every_months));
const hours = (value?: number | null) => (!value ? null : value % 24 === 0 && value >= 48 ? `${value / 24} days` : `${value} h`);

// Service contracts that plan visits by themselves and set response and fix targets
function AgreementsApp() {
  const account = useAccount();
  const manager = !!account?.isManager;
  const { overview } = useOverview();
  const [rows, setRows] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<any | null>(null);
  const [show, setShow] = useState<'all' | 'trouble' | 'active' | 'paused' | 'ended'>('all');
  const [search, setSearch] = useState('');
  const [saves, setSaves] = useState(0);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setRows(await rpc('field', 'list_agreements'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => {
    load();
  }, []);

  const lead = overview?.settings?.agreement_lead_days ?? 14;
  const active = (rows || []).filter((row) => row.status === 'active');
  const dueSoon = active.filter((row) => row.next_visit <= addDaysLocal(today(), lead)).length;
  const openJobs = (rows || []).reduce((sum, row) => sum + Number(row.open_jobs || 0), 0);
  const trouble = (rows || []).reduce((sum, row) => sum + Number(row.breached || 0) + Number(row.at_risk || 0), 0);
  const troubled = (rows || []).filter((row) => Number(row.breached || 0) + Number(row.at_risk || 0) > 0);
  const countOf = (key: string) => (key === 'all' ? (rows || []).length : key === 'trouble' ? troubled.length : (rows || []).filter((row) => row.status === key).length);
  const shown = useMemo(() => {
    const q = search.trim().toLowerCase();
    return (rows || []).filter((row) => (show === 'all' || (show === 'trouble' ? troubled.includes(row) : row.status === show))
      && (!q || [row.title, row.customer_name, row.job_type].some((v) => String(v || '').toLowerCase().includes(q))));
  }, [rows, show, search]);
  const clear = () => { setShow('all'); setSearch(''); };

  const plan = () => run(async () => {
    try {
      const result = await rpc('field', 'run_agreements');
      const made = Number(result.created || 0);
      if (made) toast.success(made === 1 ? '1 visit planned' : `${made} visits planned`, { detail: 'They are waiting to be booked on the Dispatch board' });
      else toast.info('Nothing to plan yet', { detail: `Visits are planned ${lead} days ahead` });
      await load();
    } catch (err: any) {
      toast.error('Visits weren’t planned', { detail: err.message });
    }
  });

  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div>
          <h1>Agreements</h1>
          <p className="muted">Regular service contracts. Visits are planned {lead} days ahead, with response and fix targets on every job.</p>
        </div>
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
          {manager && rows && active.length > 0 && <button onClick={plan} disabled={busy} aria-busy={busy}><Glyph d={GLYPHS.repeat} /> {busy ? 'Planning…' : 'Plan upcoming visits'}</button>}
          {manager && <button className="primary" onClick={() => setEditing({})}><Icon name="plus" size={16} /> New agreement</button>}
        </div>
      </div>

      <ErrorNotice message={error} onRetry={() => load()} />

      <PlanCandidates canOffer={manager} refreshKey={saves} onOffer={(draft) => setEditing(draft)} />

      {!rows ? (error ? null : <SkeletonStats count={3} />) : rows.length > 0 && (
        <div className={s.tiles}>
          <div className={s.tile}>
            <span className={s.tileLabel}><Glyph d={GLYPHS.repeat} size={15} /> Active agreements</span>
            <span className={s.tileValue}>{active.length}</span>
            <span className={s.tileNote}>{dueSoon} with a visit in the next {lead} days</span>
          </div>
          <Link href="/dashboard/field" className={s.tile}>
            <span className={s.tileLabel}><Icon name="scheduler" size={15} /> Open visits</span>
            <span className={s.tileValue}>{openJobs}</span>
            <span className={s.tileNote}>Jobs under an agreement, not finished yet</span>
          </Link>
          <div className={`${s.tile} ${trouble ? s.tileWarn : ''}`}>
            <span className={s.tileLabel}><Icon name="warn" size={15} /> Targets at risk or missed</span>
            <span className={s.tileValue}>{trouble}</span>
            <span className={s.tileNote}>{trouble ? 'Book these first' : 'Every target is on track'}</span>
          </div>
        </div>
      )}

      {rows && troubled.length > 0 && (
        <div className={`${s.attention} ${troubled.some((row) => Number(row.breached) > 0) ? s.attentionBad : ''}`} role="note" aria-label="Needs attention">
          <Icon name="warn" size={16} />
          <span>
            <strong>{troubled.length} {troubled.length === 1 ? 'agreement has' : 'agreements have'} targets at risk or missed</strong>
            {troubled.slice(0, 3).map((row) => `${row.customer_name}: ${[Number(row.breached) ? `${row.breached} missed` : '', Number(row.at_risk) ? `${row.at_risk} at risk` : ''].filter(Boolean).join(', ')}`).join(' · ')}
          </span>
          <button type="button" className="small" onClick={() => setShow('trouble')}>Show them</button>
        </div>
      )}

      {rows && rows.length > 0 && (
        <div className={s.toolbar} role="search" aria-label="Find agreements">
          <input type="search" aria-label="Search agreements" placeholder="Search by agreement, customer or job type" value={search} onChange={(e) => setSearch(e.target.value)} />
          <div className={s.segWrap}>
            <Segmented label="Show agreements" value={show} onChange={setShow} options={[
              { value: 'all', label: `All (${countOf('all')})` }, { value: 'trouble', label: `At risk (${countOf('trouble')})` },
              { value: 'active', label: `Active (${countOf('active')})` }, { value: 'paused', label: `Paused (${countOf('paused')})` }, { value: 'ended', label: `Ended (${countOf('ended')})` }
            ]} />
          </div>
          {(show !== 'all' || search) && <button type="button" className="small ghost" onClick={clear}>Clear filters</button>}
          <span className={`${s.toolbarEnd} ${s.num}`} role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'agreement' : 'agreements'}</span>
        </div>
      )}

      {!rows ? (error ? null : <SkeletonTable rows={3} columns={5} />) : rows.length > 0 && shown.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="No agreements match" line="Try another word or show every agreement." action={{ label: 'Clear filters', onClick: clear }} /></div>
      ) : rows.length === 0 ? (
        <div className="card">
          <EmptyState icon="scheduler" title="No service agreements yet" line="Set one up for each customer you service on a schedule. Visits get planned for you, with response times you promise."
            action={manager ? { label: 'New agreement', onClick: () => setEditing({}) } : undefined} />
        </div>
      ) : (
        <div className={`card ${s.list}`}>
          {shown.map((row) => {
            const [tone, label] = STATUS[row.status] || ['', row.status];
            return (
              <div key={row.id} className={`${s.agreement} ${manager ? s.clickable : ''}`} onClick={(e) => { if (manager && !(e.target as HTMLElement).closest('a')) setEditing(row); }}>
                <div className={s.jobMain}>
                  {manager ? <button type="button" className={s.linkButton} onClick={() => setEditing(row)} aria-label={`Edit agreement ${row.title}`}>{row.title}</button> : <strong>{row.title}</strong>}
                  <span className={s.jobNumber}>{row.customer_name}{row.job_type ? ` · ${row.job_type}` : ''}</span>
                </div>
                <div className={s.cell}>
                  <span>{howOften(row)}</span>
                  <span className={s.cellSub}>{row.status === 'active' ? `Next visit ${formatDate(row.next_visit)}` : row.ends_on ? `Ends ${formatDate(row.ends_on)}` : '—'}</span>
                </div>
                <div className={`${s.cell} ${s.hideSm}`}>
                  <span>{hours(row.response_hours) ? `Respond in ${hours(row.response_hours)}` : 'No response target'}</span>
                  <span className={s.cellSub}>{hours(row.resolution_hours) ? `Fix in ${hours(row.resolution_hours)}` : 'No fix target'}{row.bill_visits ? ' · Visits billed' : ' · Visits included'}</span>
                </div>
                <div className={`${s.cell} ${s.hideSm}`}>
                  <span>{row.visits_done} done · <Link href={`/dashboard/field?agreement=${row.id}`}>{row.open_jobs} open</Link></span>
                  <span className={s.cellSub}>{row.last_visit ? `Last visit ${formatDate(row.last_visit)}` : 'No visits yet'}</span>
                </div>
                <div className={s.pills}>
                  {Number(row.breached) > 0 && <span className="badge overdue">! {row.breached} missed</span>}
                  {Number(row.at_risk) > 0 && <span className="badge waiting">{row.at_risk} at risk</span>}
                  <span className={`badge ${tone}`}>{label}</span>
                </div>
              </div>
            );
          })}
        </div>
      )}

      {editing && <AgreementForm agreement={editing.id ? editing : null} draft={editing.id ? null : editing} jobTypes={overview?.job_types || []} onClose={() => setEditing(null)} onSaved={async () => { setSaves((n) => n + 1); await load(); }} />}
    </div>
  );
}

function addDaysLocal(day: string, count: number) {
  const date = new Date(`${day}T12:00:00Z`);
  date.setUTCDate(date.getUTCDate() + count);
  return date.toISOString().slice(0, 10);
}

const blank = (value: any) => (value === null || value === undefined ? '' : String(value));

function AgreementForm({ agreement, draft, jobTypes, onClose, onSaved }: { agreement: any | null; draft?: any; jobTypes: any[]; onClose: () => void; onSaved: () => void }) {
  const [customers, setCustomers] = useState<any[]>([]);
  // An existing agreement, or a new one prefilled from "Customers to offer an agreement"
  const seed = agreement || draft || null;
  const [form, setForm] = useState({
    title: blank(seed?.title),
    customer_id: blank(seed?.customer_id),
    customer_name: seed?.customer_id ? '' : blank(seed?.customer_name),
    customer_phone: blank(seed?.customer_phone),
    customer_email: blank(seed?.customer_email),
    site_address: blank(seed?.site_address),
    job_type_id: blank(seed?.job_type_id),
    every_months: blank(seed?.every_months ?? 12),
    visit_days: (seed?.visit_days || []) as number[],
    next_visit: blank(seed?.next_visit),
    ends_on: blank(seed?.ends_on),
    response_hours: blank(seed?.response_hours),
    resolution_hours: blank(seed?.resolution_hours),
    bill_visits: agreement ? !!agreement.bill_visits : true,
    status: agreement?.status || 'active',
    notes: blank(agreement?.notes)
  });
  const [error, setError] = useState('');
  const set = (key: string, value: any) => setForm((current) => ({ ...current, [key]: value }));

  useEffect(() => {
    api.get('/api/accounting/customers').then(setCustomers).catch(() => setCustomers([]));
  }, []);

  const pickCustomer = (id: string) => {
    const customer = customers.find((row) => row.id === id);
    setForm((current) => ({ ...current, customer_id: id, customer_name: id ? '' : current.customer_name, site_address: customer && !current.site_address ? blank(customer.address) : current.site_address }));
  };

  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('field', 'save_agreement', { p_agreement: agreement?.id || null, p_data: { ...form, visit_days: form.visit_days.length ? form.visit_days : null } });
        toast.success(agreement ? 'Agreement saved' : 'Agreement created', { detail: `${form.title}. Use “Plan upcoming visits” to add the next jobs.` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={agreement ? 'Edit agreement' : 'New agreement'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Name<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} placeholder="e.g. Annual boiler service" /></label>
          <label>Customer
            <select value={form.customer_id} onChange={(e) => pickCustomer(e.target.value)}>
              <option value="">Someone new (type below)</option>
              {customers.map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}
            </select>
          </label>
          {!form.customer_id && <label>Customer name<input required maxLength={200} value={form.customer_name} onChange={(e) => set('customer_name', e.target.value)} /></label>}
          <label>Job type
            <select value={form.job_type_id} onChange={(e) => set('job_type_id', e.target.value)}>
              <option value="">No type</option>
              {jobTypes.filter((row) => row.active || row.id === form.job_type_id).map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}
            </select>
          </label>
          <label style={{ gridColumn: '1 / -1' }}>Site address<input maxLength={500} value={form.site_address} onChange={(e) => set('site_address', e.target.value)} /></label>
          <label>Phone<input type="tel" maxLength={40} value={form.customer_phone} onChange={(e) => set('customer_phone', e.target.value)} placeholder={form.customer_id ? 'From the customer if empty' : ''} /></label>
          <label>Email<input type="email" maxLength={254} value={form.customer_email} onChange={(e) => set('customer_email', e.target.value)} placeholder={form.customer_id ? 'From the customer if empty' : ''} /></label>
          <label>How often
            <select value={form.visit_days.length ? 'days' : form.every_months}
              onChange={(e) => (e.target.value === 'days'
                ? set('visit_days', [1, 2, 3, 4, 5])
                : setForm((current) => ({ ...current, visit_days: [], every_months: e.target.value })))}>
              <option value="days">On chosen weekdays (daily or weekly)</option>
              {[1, 2, 3, 4, 6, 12, 24].map((n) => <option key={n} value={n}>{every(n)}</option>)}
              {![1, 2, 3, 4, 6, 12, 24].includes(Number(form.every_months)) && <option value={form.every_months}>{every(Number(form.every_months))}</option>}
            </select>
          </label>
          {form.visit_days.length > 0 && (
            <fieldset style={{ gridColumn: '1 / -1', border: 0, padding: 0, margin: 0 }}>
              <legend style={{ fontWeight: 500, marginBottom: 6 }}>Visit on</legend>
              <div className={s.days}>
                {WEEKDAYS.map(([day, name]) => (
                  <label key={day}>
                    <input type="checkbox" checked={form.visit_days.includes(day)}
                      disabled={form.visit_days.length === 1 && form.visit_days.includes(day)}
                      onChange={(e) => set('visit_days', e.target.checked ? [...form.visit_days, day].sort((a, b) => a - b) : form.visit_days.filter((d) => d !== day))} /> {name}
                  </label>
                ))}
              </div>
            </fieldset>
          )}
          <label>Next visit<input type="date" required value={form.next_visit} onChange={(e) => set('next_visit', e.target.value)} /></label>
          <label>Ends (optional)<input type="date" value={form.ends_on} min={form.next_visit || undefined} onChange={(e) => set('ends_on', e.target.value)} /></label>
          <label>Respond within (hours)<input type="number" min="1" max="2160" value={form.response_hours} onChange={(e) => set('response_hours', e.target.value)} placeholder="No target" /></label>
          <label>Fix within (hours)<input type="number" min="1" max="8760" value={form.resolution_hours} onChange={(e) => set('resolution_hours', e.target.value)} placeholder="No target" /></label>
          <label>Status
            <select value={form.status} onChange={(e) => set('status', e.target.value)}>
              <option value="active">Active</option>
              <option value="paused">Paused</option>
              <option value="ended">Ended</option>
            </select>
          </label>
          <label className={s.inlineCheck} style={{ gridColumn: '1 / -1' }}>
            <input type="checkbox" checked={form.bill_visits} onChange={(e) => set('bill_visits', e.target.checked)} /> Bill each visit (untick when visits are included in the contract price)
          </label>
          <label style={{ gridColumn: '1 / -1' }}>Notes for each visit<textarea rows={3} maxLength={2000} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>{agreement ? 'Save' : 'Create agreement'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
