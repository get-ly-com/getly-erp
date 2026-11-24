import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import FieldNav from '@/components/FieldNav';
import { Skills, clock, duration, useOverview } from '@/components/FieldParts';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { Avatar } from '@/components/ProjectForms';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/field.module.css';

export default function FieldSettings() {
  return <AppShell><SettingsApp /></AppShell>;
}

const TABS = [
  { key: 'types', label: 'Job types' },
  { key: 'technicians', label: 'Technicians' },
  { key: 'billing', label: 'Billing and planning' }
];
const DAYS = [[1, 'Mon'], [2, 'Tue'], [3, 'Wed'], [4, 'Thu'], [5, 'Fri'], [6, 'Sat'], [7, 'Sun']] as const;
const blank = (value: any) => (value === null || value === undefined ? '' : String(value));
const hhmm = (value: any) => (value ? String(value).slice(0, 5) : '');
const list = (text: string) => text.split(',').map((item) => item.trim()).filter(Boolean);

function SettingsApp() {
  const router = useRouter();
  const manager = !!useAccount()?.isManager;
  const { overview, error, reload } = useOverview();
  const tab = TABS.some((row) => row.key === router.query.tab) ? String(router.query.tab) : 'types';
  const [editType, setEditType] = useState<any | null>(null);
  const [editTech, setEditTech] = useState<any | null>(null);
  const setTab = (key: string) => router.replace({ pathname: router.pathname, query: key === 'types' ? {} : { tab: key } }, undefined, { shallow: true, scroll: false });

  const types: any[] = overview?.job_types || [];
  const techs: any[] = overview?.technicians || [];
  const currency = overview?.currency;
  const openNew = () => (tab === 'technicians' ? setEditTech({}) : setEditType({}));

  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div>
          <h1>Settings</h1>
          <p className="muted">The kinds of work you do, the people who do it, and how visits are billed.</p>
        </div>
        {manager && tab !== 'billing' && <button className="primary" onClick={openNew}><Icon name="plus" size={16} /> {tab === 'technicians' ? 'New technician' : 'New job type'}</button>}
      </div>

      <div className="tabs" role="tablist" aria-label="Settings" style={{ overflowX: 'auto' }}
        onKeyDown={(e) => {
          const at = TABS.findIndex((row) => row.key === tab);
          const next = e.key === 'ArrowRight' ? (at + 1) % TABS.length : e.key === 'ArrowLeft' ? (at - 1 + TABS.length) % TABS.length : -1;
          if (next < 0) return;
          e.preventDefault();
          setTab(TABS[next].key);
          (e.currentTarget.querySelectorAll<HTMLButtonElement>('[role="tab"]')[next])?.focus();
        }}>
        {TABS.map((row) => (
          <button key={row.key} type="button" role="tab" aria-selected={tab === row.key} tabIndex={tab === row.key ? 0 : -1} className={tab === row.key ? 'active' : ''} onClick={() => setTab(row.key)} style={{ minHeight: 44 }}>
            {row.label}{overview && row.key === 'types' ? ` (${types.length})` : overview && row.key === 'technicians' ? ` (${techs.length})` : ''}
          </button>
        ))}
      </div>

      <ErrorNotice message={error} onRetry={reload} />
      {overview && manager && (types.length === 0 || techs.filter((row) => row.active).length === 0) && (
        <div className={s.attention} role="note" aria-label="Needs attention">
          <Icon name="warn" size={16} />
          <span>
            <strong>Finish setting up</strong>
            {[techs.filter((row) => row.active).length === 0 ? 'Add a technician so jobs can be booked' : '', types.length === 0 ? 'Add a job type so new jobs fill in their length, rate and checklist' : ''].filter(Boolean).join(' · ')}
          </span>
          {techs.filter((row) => row.active).length === 0 && tab !== 'technicians' && <button type="button" className="small" onClick={() => setTab('technicians')}>Add a technician</button>}
        </div>
      )}
      {!manager && overview && <p className="muted" style={{ margin: 0 }}>Only owners and admins can change these.</p>}

      {!overview ? (error ? null : <SkeletonTable rows={3} columns={4} />) : tab === 'types' ? (
        types.length === 0 ? (
          <div className="card">
            <EmptyState icon="item" title="No job types yet" line="A job type fills in the length, rate, skills and checklist for you, so every visit is done the same way."
              action={manager ? { label: 'New job type', onClick: () => setEditType({}) } : undefined} />
          </div>
        ) : (
          <div className={`card ${s.list}`}>
            {types.map((row) => (
              <div key={row.id} className={`${s.settingRow} ${manager ? s.clickable : ''}`} onClick={(e) => { if (manager && !(e.target as HTMLElement).closest('button')) setEditType(row); }}>
                <div className={s.jobMain}>
                  {manager ? <button type="button" className={s.linkButton} onClick={() => setEditType(row)} aria-label={`Edit job type ${row.name}`} style={{ color: row.active ? undefined : 'var(--muted)' }}>{row.name}</button>
                    : <strong style={{ color: row.active ? undefined : 'var(--muted)' }}>{row.name}</strong>}
                  <span className={s.jobNumber}>{duration(row.duration_minutes)} · {(row.checklist || []).length} checklist steps</span>
                </div>
                <div className={s.cell}><span>{row.labour_rate !== null ? `${money(row.labour_rate, currency)} an hour` : 'Standard rate'}</span></div>
                <div className={`${s.cell} ${s.hideSm}`}><Skills skills={row.skills} /></div>
                <div className={s.pills}>{row.active ? <span className="badge active">In use</span> : <span className="badge archived">Not in use</span>}</div>
              </div>
            ))}
          </div>
        )
      ) : tab === 'technicians' ? (
        techs.length === 0 ? (
          <div className="card">
            <EmptyState icon="team" title="No technicians yet" line="Technicians are team members who go out to customers. Pick someone from your team and set their hours and skills."
              action={manager ? { label: 'New technician', onClick: () => setEditTech({}) } : undefined} />
          </div>
        ) : (
          <div className={`card ${s.list}`}>
            {techs.map((row) => (
              <div key={row.id} className={`${s.settingRow} ${manager ? s.clickable : ''}`} onClick={(e) => { if (manager && !(e.target as HTMLElement).closest('button')) setEditTech(row); }}>
                <div style={{ display: 'flex', gap: 10, alignItems: 'center', minWidth: 0 }}>
                  <Avatar name={row.display_name} size={30} />
                  <div className={s.jobMain}>
                    {manager ? <button type="button" className={s.linkButton} onClick={() => setEditTech(row)} aria-label={`Edit technician ${row.display_name}`}>{row.display_name}</button> : <strong>{row.display_name}</strong>}
                    <span className={s.jobNumber}>{row.phone || 'No phone'}{row.van_name ? ` · ${row.van_name}` : ''}</span>
                  </div>
                </div>
                <div className={s.cell}>
                  <span>{clock(hhmm(row.work_start))} to {clock(hhmm(row.work_end))}</span>
                  <span className={s.cellSub}>{DAYS.filter(([n]) => (row.work_days || []).includes(n)).map(([, label]) => label).join(', ')}</span>
                </div>
                <div className={`${s.cell} ${s.hideSm}`}><Skills skills={row.skills} /></div>
                <div className={s.pills}>{row.active ? <span className="badge active">Active</span> : <span className="badge archived">Inactive</span>}</div>
              </div>
            ))}
          </div>
        )
      ) : (
        <BillingForm overview={overview} editable={manager} onSaved={reload} />
      )}

      {editType && <JobTypeForm type={editType.id ? editType : null} currency={currency} onClose={() => setEditType(null)} onSaved={reload} />}
      {editTech && <TechnicianForm tech={editTech.id ? editTech : null} overview={overview} onClose={() => setEditTech(null)} onSaved={reload} />}
    </div>
  );
}

function JobTypeForm({ type, currency, onClose, onSaved }: { type: any | null; currency?: string; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    name: blank(type?.name),
    duration_minutes: blank(type?.duration_minutes ?? 60),
    labour_rate: blank(type?.labour_rate),
    skills: (type?.skills || []).join(', '),
    checklist: (type?.checklist || []).join('\n'),
    active: type ? !!type.active : true
  });
  const [error, setError] = useState('');
  const set = (key: string, value: any) => setForm((current) => ({ ...current, [key]: value }));
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('field', 'save_job_type', {
          p_type: type?.id || null,
          p_data: { ...form, skills: list(form.skills), checklist: form.checklist.split('\n').map((line) => line.trim()).filter(Boolean) }
        });
        toast.success(type ? 'Job type saved' : 'Job type added', { detail: form.name });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={type ? 'Edit job type' : 'New job type'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Name<input required maxLength={80} value={form.name} onChange={(e) => set('name', e.target.value)} placeholder="e.g. Boiler service" /></label>
          <label>Usually takes (minutes)<input type="number" min="15" max="1440" step="15" required value={form.duration_minutes} onChange={(e) => set('duration_minutes', e.target.value)} /></label>
          <label>Labour rate an hour{currency ? ` (${currency})` : ''}<input type="number" min="0" step="0.01" value={form.labour_rate} onChange={(e) => set('labour_rate', e.target.value)} placeholder="Use the standard rate" /></label>
          <label style={{ gridColumn: '1 / -1' }}>Skills needed<input value={form.skills} onChange={(e) => set('skills', e.target.value)} placeholder="Separate with commas, for example: gas, electrical" /></label>
          <label style={{ gridColumn: '1 / -1' }}>Checklist (one step per line)<textarea rows={5} value={form.checklist} onChange={(e) => set('checklist', e.target.value)} placeholder={'Check the pressure\nClean the filter\nTest with the customer'} /></label>
          <label className={s.inlineCheck} style={{ gridColumn: '1 / -1' }}><input type="checkbox" checked={form.active} onChange={(e) => set('active', e.target.checked)} /> In use for new jobs</label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>{type ? 'Save' : 'Add job type'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function TechnicianForm({ tech, overview, onClose, onSaved }: { tech: any | null; overview: any; onClose: () => void; onSaved: () => void }) {
  const taken = new Set((overview?.technicians || []).map((row: any) => row.user_id));
  const members: any[] = (overview?.members || []).filter((row: any) => !taken.has(row.user_id));
  const locations: any[] = overview?.locations || [];
  const [form, setForm] = useState({
    user_id: '',
    display_name: blank(tech?.display_name),
    phone: blank(tech?.phone),
    skills: (tech?.skills || []).join(', '),
    home_base: blank(tech?.home_base),
    work_start: hhmm(tech?.work_start) || '08:00',
    work_end: hhmm(tech?.work_end) || '17:00',
    work_days: (tech?.work_days || [1, 2, 3, 4, 5]) as number[],
    van_location_id: blank(tech?.van_location_id),
    create_van: false,
    active: tech ? !!tech.active : true
  });
  const [error, setError] = useState('');
  const set = (key: string, value: any) => setForm((current) => ({ ...current, [key]: value }));

  const pickMember = (id: string) => {
    const member = members.find((row) => row.user_id === id);
    setForm((current) => ({
      ...current,
      user_id: id,
      display_name: current.display_name || member?.name || (member?.email || '').split('@')[0],
      phone: current.phone || blank(member?.phone)
    }));
  };
  const toggleDay = (day: number) => set('work_days', form.work_days.includes(day) ? form.work_days.filter((n) => n !== day) : [...form.work_days, day].sort());

  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const { user_id, ...rest } = form;
        await rpc('field', 'save_technician', { p_tech: tech?.id || null, p_data: { ...rest, ...(tech ? {} : { user_id }), skills: list(form.skills) } });
        toast.success(tech ? 'Technician saved' : 'Technician added', { detail: form.create_van ? `${form.display_name} has their own van stock now` : form.display_name });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  if (!tech && members.length === 0) {
    return (
      <Modal title="New technician" onClose={onClose}>
        <EmptyState compact icon="team" title="Everyone is already a technician" line="Invite more people to your team first, then add them here."
          action={{ label: 'Invite people', href: '/dashboard/team' }} />
      </Modal>
    );
  }

  return (
    <Modal title={tech ? `Edit ${tech.display_name}` : 'New technician'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          {!tech && (
            <label style={{ gridColumn: '1 / -1' }}>Team member
              <select required value={form.user_id} onChange={(e) => pickMember(e.target.value)}>
                <option value="">Choose someone</option>
                {members.map((row) => <option key={row.user_id} value={row.user_id}>{row.name ? `${row.name} (${row.email})` : row.email}</option>)}
              </select>
            </label>
          )}
          <label>Name shown on jobs<input required maxLength={100} value={form.display_name} onChange={(e) => set('display_name', e.target.value)} /></label>
          <label>Phone<input type="tel" maxLength={40} value={form.phone} onChange={(e) => set('phone', e.target.value)} /></label>
          <label style={{ gridColumn: '1 / -1' }}>Skills<input value={form.skills} onChange={(e) => set('skills', e.target.value)} placeholder="Separate with commas" /></label>
          <label>Starts work<input type="time" required value={form.work_start} onChange={(e) => set('work_start', e.target.value)} /></label>
          <label>Finishes work<input type="time" required value={form.work_end} onChange={(e) => set('work_end', e.target.value)} /></label>
          <fieldset style={{ gridColumn: '1 / -1', border: 0, padding: 0, margin: 0 }}>
            <legend style={{ fontWeight: 500, marginBottom: 6 }}>Works on</legend>
            <div className={s.days}>
              {DAYS.map(([n, label]) => (
                <label key={n}><input type="checkbox" checked={form.work_days.includes(n)} onChange={() => toggleDay(n)} /> {label}</label>
              ))}
            </div>
          </fieldset>
          <label style={{ gridColumn: '1 / -1' }}>Starts the day from<input maxLength={300} value={form.home_base} onChange={(e) => set('home_base', e.target.value)} placeholder="Home or depot address" /></label>
          <label>Van stock
            <select value={form.van_location_id} onChange={(e) => set('van_location_id', e.target.value)} disabled={form.create_van}>
              <option value="">No van (parts come from the warehouse)</option>
              {locations.map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}
            </select>
          </label>
          {!form.van_location_id && (
            <label className={s.inlineCheck} style={{ alignSelf: 'end' }}>
              <input type="checkbox" checked={form.create_van} onChange={(e) => set('create_van', e.target.checked)} /> Make a stock location for their van
            </label>
          )}
          {tech && <label className={s.inlineCheck} style={{ gridColumn: '1 / -1' }}><input type="checkbox" checked={form.active} onChange={(e) => set('active', e.target.checked)} /> Active (can be booked)</label>}
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy || form.work_days.length === 0}>{tech ? 'Save' : 'Add technician'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function BillingForm({ overview, editable, onSaved }: { overview: any; editable: boolean; onSaved: () => void }) {
  const settings = overview?.settings || {};
  const [form, setForm] = useState({
    labour_rate: blank(settings.labour_rate ?? 0),
    auto_invoice: settings.auto_invoice !== false,
    agreement_lead_days: blank(settings.agreement_lead_days ?? 14)
  });
  const [error, setError] = useState('');
  useEffect(() => {
    setForm({ labour_rate: blank(settings.labour_rate ?? 0), auto_invoice: settings.auto_invoice !== false, agreement_lead_days: blank(settings.agreement_lead_days ?? 14) });
  }, [overview]);
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('field', 'save_settings', { p_data: form });
        toast.success('Settings saved');
        setError('');
        await onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <form className="card" onSubmit={submit} style={{ display: 'grid', gap: 16, maxWidth: 640 }}>
      <div className="form-grid">
        <label>Standard labour rate an hour ({overview?.currency})
          <input type="number" min="0" step="0.01" value={form.labour_rate} disabled={!editable} onChange={(e) => setForm({ ...form, labour_rate: e.target.value })} />
          <small className="muted">Used when a job type has no rate of its own</small>
        </label>
        <label>Plan agreement visits (days ahead)
          <input type="number" min="0" max="90" value={form.agreement_lead_days} disabled={!editable} onChange={(e) => setForm({ ...form, agreement_lead_days: e.target.value })} />
          <small className="muted">How early a planned visit shows up to be booked</small>
        </label>
        <label className={s.inlineCheck} style={{ gridColumn: '1 / -1' }}>
          <input type="checkbox" checked={form.auto_invoice} disabled={!editable} onChange={(e) => setForm({ ...form, auto_invoice: e.target.checked })} />
          Draft an invoice when a job is completed
        </label>
      </div>
      <p className="muted" style={{ margin: 0 }}>Draft invoices wait in Accounting until someone sends them. Visits under an agreement that includes them are not billed.</p>
      <ErrorNotice message={error} />
      {editable && <div className="form-actions" style={{ marginTop: 0 }}><button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save settings'}</button></div>}
    </form>
  );
}
