import { FormEvent, useEffect, useRef, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import { addDays, timeZone } from '@/components/HrWork';
import Icon from '@/components/Icon';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/visitors.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Visitors: a reception desk log. Hosts pre-register the people they expect; reception signs them in and out,
// signs in walk-ins and prints the fire roll call of everyone on site. Members see only their own visitors.
export default function Visitors() {
  return <AppShell><VisitorsApp /></AppShell>;
}

type Tab = 'today' | 'roll' | 'history';

const PURPOSES: Record<string, string> = {
  meeting: 'Meeting', interview: 'Interview', contractor: 'Contractor', delivery: 'Delivery', other: 'Other',
};
const STATUS: Record<string, { label: string; cls: string }> = {
  expected: { label: 'Expected', cls: 'scheduled' },
  on_site: { label: 'On site', cls: 'active' },
  left: { label: 'Left', cls: 'closed' },
  cancelled: { label: 'Cancelled', cls: 'cancelled' },
};

const dayText = (iso: string, opts: Intl.DateTimeFormatOptions = { weekday: 'short', day: 'numeric', month: 'short' }) =>
  iso ? new Date(`${iso.slice(0, 10)}T00:00:00`).toLocaleDateString(undefined, opts) : '';
const clock = (local?: string | null) => (local ? local.slice(11, 16) : '');
const whenText = (v: any, today: string) => {
  const local: string | null = v.arrived_local;
  if (local) {
    const day = local.slice(0, 10);
    return day === today ? clock(local) : `${dayText(day)} ${clock(local)}`;
  }
  return v.expected_date ? `${dayText(v.expected_date)}${v.expected_time ? ` ${v.expected_time}` : ''}` : '';
};
const who = (v: any) => [v.company, PURPOSES[v.purpose]].filter(Boolean).join(' · ');

function VisitorsApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<Tab>('today');
  const [form, setForm] = useState<any>(null);
  const [signing, setSigning] = useState<any>(null);
  const [settings, setSettings] = useState(false);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc('hr', 'visitors_overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);
  // Keep the desk view fresh while it is left open at reception
  useEffect(() => {
    const id = window.setInterval(() => { if (document.visibilityState === 'visible') load(); }, 60000);
    return () => window.clearInterval(id);
  }, []);

  const act = (work: () => Promise<any>, done?: (result: any) => void) => run(async () => {
    try {
      const result = await work();
      await load();
      done?.(result);
      return true;
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
      await load();
      return false;
    }
  });

  const desk = data && (data.role === 'manager' || data.role === 'reception');
  const head = (
    <div className="page-head no-print">
      <div>
        <h1>Visitors</h1>
        <p className="muted">{desk ? 'Sign visitors in and out, and see who is on site right now.' : 'Pre-register the people coming to see you, so reception knows to expect them.'}</p>
      </div>
      {data && (
        <div className="row-actions">
          {data.role === 'manager' && <button className="always" onClick={() => setSettings(true)}><Icon name="settings" size={15} /> Visitor settings</button>}
          <button className={`${desk ? '' : 'primary '}always`} onClick={() => setForm(blankVisitor(data, false))}><Icon name="clock" size={15} /> Pre-register</button>
          {desk && <button className="primary always" onClick={() => setForm(blankVisitor(data, true))}><Icon name="plus" size={15} /> Sign in a visitor</button>}
        </div>
      )}
    </div>
  );

  if (!data) return <div className="stack"><HrNav />{head}{error ? <ErrorNotice title="Visitors didn’t load" message={error} onRetry={load} /> : <><SkeletonStats count={4} /><SkeletonTable rows={5} columns={5} /></>}</div>;

  const st = data.settings;
  const stats = data.stats;
  const browserTz = timeZone();
  const needsAgreement = st.require_safety || st.require_nda;

  const signIn = (v: any) => {
    // One tap, unless the visitor still has to confirm the safety briefing or NDA
    const missing = (st.require_safety && !v.safety_confirmed) || (st.require_nda && !v.nda_signed);
    if (needsAgreement && missing) { setSigning(v); return; }
    act(() => rpc('hr', 'visitor_sign_in', { p_id: v.id, p_data: {} }), () => toast.success('Signed in', { detail: `${v.visitor_name} is on site` }));
  };
  const signOut = (v: any) => act(() => rpc('hr', 'visitor_sign_out', { p_id: v.id }), () => toast.success('Signed out', { detail: `${v.visitor_name} has left` }));
  const signOutAll = async () => {
    const n = data.on_site.length;
    if (!(await confirmDialog(`Sign out all ${n} ${n === 1 ? 'visitor' : 'visitors'} still on site? Use this at the end of the day once the building is clear.`))) return;
    act(() => rpc('hr', 'visitor_sign_out', { p_id: null }), (count) => toast.success('Everyone signed out', { detail: `${count} ${count === 1 ? 'visitor' : 'visitors'}` }));
  };
  const cancel = async (v: any) => {
    if (!(await confirmDialog(`Cancel the visit from ${v.visitor_name}?`))) return;
    act(() => rpc('hr', 'visitor_cancel', { p_id: v.id }), () => { setForm(null); toast.success('Visit cancelled', { detail: v.visitor_name }); });
  };
  const remove = async (v: any) => {
    if (!(await confirmDialog(`Delete the record of ${v.visitor_name}? This cannot be undone.`))) return;
    act(() => rpc('hr', 'visitor_delete', { p_id: v.id }), () => { setForm(null); toast.success('Visitor record deleted', { detail: v.visitor_name }); });
  };
  const edit = (v: any) => setForm(visitorForm(v));

  return (
    <div className="stack">
      <div className="no-print"><HrNav /></div>
      {head}
      {error && <div className="no-print"><ErrorNotice message={error} onRetry={load} /></div>}

      <div className="stats no-print">
        <div className="card"><div className="stat-label">Expected today</div><div className="stat-value">{stats.expected_today}</div></div>
        <div className="card"><div className="stat-label">On site now</div><div className="stat-value">{stats.on_site_now}</div></div>
        <div className="card"><div className="stat-label">Signed in today</div><div className="stat-value">{stats.signed_in_today}</div></div>
        <div className="card"><div className="stat-label">Still on site after closing</div><div className="stat-value">{stats.after_closing}</div><div className="muted">Closing time {st.closing_time}</div></div>
      </div>

      {data.role === 'manager' && !st.time_zone_set && st.time_zone === 'UTC' && browserTz !== 'UTC' && (
        <p className="notice no-print" role="status">Times use UTC. If your office is in {browserTz}, set the time zone in <button type="button" className="link" onClick={() => setSettings(true)}>Visitor settings</button> so today and closing time are right.</p>
      )}
      {!desk && (
        <p className="muted small no-print">You see the visitors you host or added. Reception signs them in and out.</p>
      )}

      <div className="tabs no-print" role="tablist">
        <button role="tab" aria-selected={tab === 'today'} className={tab === 'today' ? 'active' : ''} onClick={() => setTab('today')}>Today</button>
        <button role="tab" aria-selected={tab === 'roll'} className={tab === 'roll' ? 'active' : ''} onClick={() => setTab('roll')}>Who is on site now{data.on_site.length ? ` (${data.on_site.length})` : ''}</button>
        <button role="tab" aria-selected={tab === 'history'} className={tab === 'history' ? 'active' : ''} onClick={() => setTab('history')}>History</button>
      </div>

      {tab === 'today' && (
        <>
          <div className={s.columns}>
            <div className="card">
              <div className={s.colHead}>
                <h2>Expected <span className="muted small">{data.expected.length}</span></h2>
              </div>
              {data.expected.length === 0 && data.overdue.length === 0 ? (
                <EmptyState compact icon="contact" title="Nobody expected today" line={desk ? 'Visitors that hosts pre-register show here on the day.' : 'Pre-register a visitor and reception will see them here on the day.'}
                  action={{ label: 'Pre-register a visitor', onClick: () => setForm(blankVisitor(data, false)) }} />
              ) : (
                <ul className={s.list}>
                  {data.expected.map((v: any) => (
                    <VisitorRow key={v.id} v={v} data={data} busy={busy} onEdit={edit} onSignIn={signIn} onCancel={cancel} />
                  ))}
                  {data.overdue.map((v: any) => (
                    <VisitorRow key={v.id} v={v} data={data} busy={busy} late onEdit={edit} onSignIn={signIn} onCancel={cancel} />
                  ))}
                </ul>
              )}
            </div>
            <div className="card">
              <div className={s.colHead}>
                <h2>On site <span className="muted small">{data.on_site.length}</span></h2>
                {desk && data.on_site.length > 1 && <button className="small always" disabled={busy} onClick={signOutAll}>Sign out everyone</button>}
              </div>
              {data.on_site.length === 0 ? (
                <EmptyState compact icon="company" title="No visitors on site" line={desk ? 'Signed in visitors show here until they sign out.' : 'Your visitors show here once reception signs them in.'} />
              ) : (
                <ul className={s.list}>
                  {data.on_site.map((v: any) => (
                    <VisitorRow key={v.id} v={v} data={data} busy={busy} onEdit={edit} onSignOut={signOut} />
                  ))}
                </ul>
              )}
            </div>
          </div>

          {data.upcoming.length > 0 && (
            <div className="card">
              <div className={s.colHead}><h2>Coming up <span className="muted small">{data.upcoming.length}</span></h2></div>
              <ul className={s.list}>
                {data.upcoming.map((v: any) => (
                  <VisitorRow key={v.id} v={v} data={data} busy={busy} onEdit={edit} onCancel={cancel} />
                ))}
              </ul>
            </div>
          )}
        </>
      )}

      {tab === 'roll' && <RollCall data={data} desk={desk} busy={busy} onSignOut={signOut} />}
      {tab === 'history' && <History data={data} onOpen={edit} />}

      {form && (
        <VisitorDrawer visitor={form} data={data} desk={desk} busy={busy} onClose={() => setForm(null)}
          onCancel={form._view?.can_cancel ? () => cancel(form._view) : undefined}
          onDelete={form._view?.can_delete ? () => remove(form._view) : undefined}
          onSave={(payload) => act(() => rpc('hr', 'visitor_save', { p_data: payload }), () => {
            setForm(null);
            if (payload.sign_in) toast.success('Signed in', { detail: `${payload.visitor_name} is on site` });
            else toast.success(payload.id ? 'Visitor saved' : 'Visitor pre-registered', { detail: `${payload.visitor_name}, ${dayText(payload.expected_date)}${payload.expected_time ? ` at ${payload.expected_time}` : ''}` });
          })} />
      )}
      {signing && (
        <SignInDrawer visitor={signing} data={data} busy={busy} onClose={() => setSigning(null)}
          onSave={(payload) => act(() => rpc('hr', 'visitor_sign_in', { p_id: signing.id, p_data: payload }), () => {
            toast.success('Signed in', { detail: `${signing.visitor_name} is on site` });
            setSigning(null);
          })} />
      )}
      {settings && data.role === 'manager' && <SettingsDrawer data={data} busy={busy} act={act} onClose={() => setSettings(false)} />}
    </div>
  );
}

function StatusBadge({ v }: { v: any }) {
  const x = STATUS[v.status] || STATUS.expected;
  return <span className={`badge ${x.cls}`}>{x.label}</span>;
}

function VisitorRow({ v, data, busy, late, onEdit, onSignIn, onSignOut, onCancel }: {
  v: any; data: any; busy: boolean; late?: boolean; onEdit: (v: any) => void;
  onSignIn?: (v: any) => void; onSignOut?: (v: any) => void; onCancel?: (v: any) => void;
}) {
  const onSite = v.status === 'on_site';
  const afterClose = onSite && (data.after_closing || (v.arrived_local || '').slice(0, 10) < data.today);
  return (
    <li className={`${s.item} ${onSite ? s.onSite : late ? s.late : s.expected}`}>
      <span className={s.itemText}>
        <strong>{v.visitor_name}</strong>
        <span className="muted small">{[who(v), v.host ? `to see ${v.host}` : ''].filter(Boolean).join(' · ')}</span>
        <span className="small">
          {onSite ? `In since ${whenText(v, data.today)}` : late ? `Was expected ${whenText(v, data.today)}` : v.expected_date === data.today ? (v.expected_time ? `Expected at ${v.expected_time}` : 'Expected today') : whenText(v, data.today)}
          {v.badge_number ? ` · Badge ${v.badge_number}` : ''}{v.vehicle_reg ? ` · ${v.vehicle_reg}` : ''}{v.walk_in ? ' · Walk-in' : ''}
        </span>
        {afterClose && <span className={s.warnLine}><Icon name="warn" size={13} />Still on site after closing</span>}
        {late && <span className={s.warnLine}><Icon name="warn" size={13} />Not signed in</span>}
      </span>
      <span className="row-actions">
        {(v.can_edit || !v.can_sign_in) && <button className="small always" onClick={() => onEdit(v)}>{v.can_edit ? 'Edit' : 'View'}</button>}
        {onCancel && v.can_cancel && !v.can_sign_in && <button className="small always" disabled={busy} onClick={() => onCancel(v)}>Cancel</button>}
        {onSignIn && v.can_sign_in && <button className={`primary always ${s.big}`} disabled={busy} onClick={() => onSignIn(v)}>Sign in</button>}
        {onSignOut && v.can_sign_out && <button className={`always ${s.big}`} disabled={busy} onClick={() => onSignOut(v)}>Sign out</button>}
        {!v.can_sign_in && !v.can_sign_out && <StatusBadge v={v} />}
      </span>
    </li>
  );
}

function RollCall({ data, desk, busy, onSignOut }: { data: any; desk: boolean; busy: boolean; onSignOut: (v: any) => void }) {
  const list: any[] = data.on_site;
  const printed = new Date().toLocaleString(undefined, { weekday: 'short', day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' });
  return (
    <div className={`card ${s.roll}`}>
      <div className={s.rollHead}>
        <div>
          <h2 className={s.rollTitle}>Who is on site now</h2>
          <p className="muted" style={{ margin: '4px 0 0' }}>Fire roll call of visitors. Tick each person at the assembly point.{desk ? '' : ' This shows only your visitors.'}</p>
          <p className={`${s.printOnly} small`}>Printed {printed}</p>
        </div>
        <div style={{ display: 'flex', gap: 12, alignItems: 'center' }}>
          <div style={{ textAlign: 'right' }}>
            <div className={s.rollCount}>{list.length}</div>
            <div className="muted small">{list.length === 1 ? 'visitor on site' : 'visitors on site'}</div>
          </div>
          <button className="primary always no-print" onClick={() => window.print()}><Icon name="docs" size={15} /> Print</button>
        </div>
      </div>
      {list.length === 0 ? (
        <EmptyState compact tone="done" icon="inbox" title="No visitors on site" line="Nobody is signed in right now." />
      ) : (
        <div className="table-wrap">
          <table className={s.rollTable}>
            <thead><tr><th style={{ width: 40 }}>Here</th><th>Visitor</th><th>Host</th><th>Signed in</th><th>Badge</th><th>Vehicle</th>{desk && <th className="no-print" />}</tr></thead>
            <tbody>
              {list.map((v) => (
                <tr key={v.id}>
                  <td><span className={s.tick} aria-hidden /></td>
                  <td><strong>{v.visitor_name}</strong><div className="muted small">{who(v)}</div>{v.phone && <div className="small">{v.phone}</div>}</td>
                  <td>{v.host || <span className="muted">None</span>}{v.host_phone && <div className="small">{v.host_phone}</div>}</td>
                  <td>{whenText(v, data.today)}</td>
                  <td>{v.badge_number || <span className="muted">None</span>}</td>
                  <td>{v.vehicle_reg || <span className="muted">None</span>}</td>
                  {desk && <td className="no-print">{v.can_sign_out && <button className="small always" disabled={busy} onClick={() => onSignOut(v)}>Sign out</button>}</td>}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}

function History({ data, onOpen }: { data: any; onOpen: (v: any) => void }) {
  const [q, setQ] = useState('');
  const [from, setFrom] = useState(addDays(data.today, -30));
  const [to, setTo] = useState(data.today);
  const [status, setStatus] = useState('');
  const [result, setResult] = useState<any>(null);
  const [error, setError] = useState('');
  const latest = useRef(0);

  useEffect(() => {
    const ticket = ++latest.current;
    const timer = window.setTimeout(async () => {
      try {
        const r = await rpc('hr', 'visitors_history', { p_search: q || null, p_from: from || null, p_to: to || null, p_status: status || null });
        if (ticket === latest.current) { setResult(r); setError(''); }
      } catch (err: any) {
        if (ticket === latest.current) setError(err.message);
      }
    }, 250);
    return () => window.clearTimeout(timer);
  }, [q, from, to, status, data]);

  const list: any[] = result?.rows || [];
  return (
    <div className="card">
      <div className={s.filters}>
        <label className={s.search}>Search<input type="search" placeholder="Name, company, host, badge or vehicle" value={q} onChange={(e) => setQ(e.target.value)} /></label>
        <label>From<input type="date" value={from} onChange={(e) => setFrom(e.target.value)} /></label>
        <label>To<input type="date" value={to} onChange={(e) => setTo(e.target.value)} /></label>
        <label>Status
          <select value={status} onChange={(e) => setStatus(e.target.value)}>
            <option value="">All</option>
            {Object.entries(STATUS).map(([k, x]) => <option key={k} value={k}>{x.label}</option>)}
          </select>
        </label>
      </div>
      {error && <ErrorNotice message={error} />}
      {!result && !error ? <SkeletonTable rows={5} columns={6} /> : list.length === 0 ? (
        <EmptyState compact icon="search" title="No visits found" line="Try another search or a wider date range." />
      ) : (
        <>
          <div className="table-wrap">
            <table className={s.table}>
              <thead><tr><th>Day</th><th>Visitor</th><th>Host</th><th>Purpose</th><th>In</th><th>Out</th><th>Badge</th><th>Status</th></tr></thead>
              <tbody>
                {list.map((v) => (
                  <tr key={v.id} className={v.status === 'cancelled' ? s.muted : ''} style={{ cursor: 'pointer' }} tabIndex={0}
                    onClick={() => onOpen(v)} onKeyDown={(e) => { if (e.key === 'Enter') onOpen(v); }}>
                    <td>{dayText(v.arrived_local || v.expected_date)}</td>
                    <td><strong>{v.visitor_name}</strong>{v.company && <div className="muted small">{v.company}</div>}</td>
                    <td>{v.host || <span className="muted">None</span>}</td>
                    <td>{PURPOSES[v.purpose]}</td>
                    <td>{clock(v.arrived_local) || <span className="muted">{v.expected_time ? `Due ${v.expected_time}` : 'Not in'}</span>}</td>
                    <td>{v.left_local ? (v.left_local.slice(0, 10) === (v.arrived_local || '').slice(0, 10) ? clock(v.left_local) : `${dayText(v.left_local)} ${clock(v.left_local)}`) : ''}</td>
                    <td>{v.badge_number || ''}</td>
                    <td><StatusBadge v={v} /></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <p className={s.hint}>{result.limited ? `Showing the latest 500 of ${result.total}. Narrow the dates to see the rest.` : `${result.total} ${result.total === 1 ? 'visit' : 'visits'}`}</p>
        </>
      )}
    </div>
  );
}

const blankVisitor = (data: any, signIn: boolean) => ({
  visitor_name: '', company: '', phone: '', email: '',
  host_employee_id: data.role === 'member' ? (data.my_employee_id || '') : '',
  purpose: 'meeting', expected_date: data.today, expected_time: '', badge_number: '', vehicle_reg: '', notes: '',
  sign_in: signIn, safety_confirmed: false, nda_signed: false,
});
const visitorForm = (v: any) => ({
  id: v.id, visitor_name: v.visitor_name, company: v.company || '', phone: v.phone || '', email: v.email || '',
  host_employee_id: v.host_employee_id || '', host_user_id: v.host_user_id || '', purpose: v.purpose,
  expected_date: v.expected_date || '', expected_time: v.expected_time || '', badge_number: v.badge_number || '',
  vehicle_reg: v.vehicle_reg || '', notes: v.notes || '', sign_in: false, _view: v,
});

function VisitorDrawer({ visitor, data, desk, busy, onClose, onSave, onCancel, onDelete }: {
  visitor: any; data: any; desk: boolean; busy: boolean; onClose: () => void; onSave: (form: any) => void; onCancel?: () => void; onDelete?: () => void;
}) {
  const [form, setForm] = useState<any>(visitor);
  const set = (patch: any) => setForm((f: any) => ({ ...f, ...patch }));
  const view = visitor._view;
  const readOnly = view && !view.can_edit;
  const st = data.settings;
  const walkIn = !!form.sign_in;
  const hosts: any[] = desk ? data.hosts : data.hosts.filter((h: any) => h.is_me);
  const missingAgreement = walkIn && ((st.require_safety && !form.safety_confirmed) || (st.require_nda && !form.nda_signed));

  const submit = (event: FormEvent) => {
    event.preventDefault();
    const { _view, ...rest } = form;
    onSave({ ...rest, host_employee_id: rest.host_employee_id || null, host_user_id: rest.host_employee_id ? null : (rest.host_user_id || null) });
  };

  const title = view ? (readOnly ? view.visitor_name : `Change ${view.visitor_name}`) : walkIn ? 'Sign in a visitor' : 'Pre-register a visitor';
  return (
    <Drawer open title={title} subtitle={view ? `${STATUS[view.status]?.label}${view.added_by ? `, added by ${view.added_by}` : ''}` : walkIn ? 'A walk-in, signed in now' : 'Reception will see them on the day'} onClose={onClose}
      footer={<>
        {onDelete && <button type="button" className="danger" disabled={busy} onClick={onDelete}>Delete</button>}
        {onCancel && <button type="button" disabled={busy} onClick={onCancel}>Cancel visit</button>}
        <button type="button" onClick={onClose}>Close</button>
        {!readOnly && <button className="primary" form="visitor-form" disabled={busy || missingAgreement}>{walkIn ? 'Sign in' : view ? 'Save visitor' : 'Pre-register'}</button>}
      </>}>
      {readOnly ? (
        <dl className="form-grid">
          <div><dt className="muted small">Company</dt><dd>{view.company || 'None'}</dd></div>
          <div><dt className="muted small">Purpose</dt><dd>{PURPOSES[view.purpose]}</dd></div>
          <div><dt className="muted small">Host</dt><dd>{view.host || 'None'}</dd></div>
          <div><dt className="muted small">Contact</dt><dd>{[view.phone, view.email].filter(Boolean).join(', ') || 'None'}</dd></div>
          <div><dt className="muted small">Expected</dt><dd>{view.expected_date ? `${dayText(view.expected_date)}${view.expected_time ? ` ${view.expected_time}` : ''}` : 'Walk-in'}</dd></div>
          <div><dt className="muted small">Signed in</dt><dd>{view.arrived_local ? `${dayText(view.arrived_local)} ${clock(view.arrived_local)}${view.signed_in_by ? ` by ${view.signed_in_by}` : ''}` : 'No'}</dd></div>
          <div><dt className="muted small">Signed out</dt><dd>{view.left_local ? `${dayText(view.left_local)} ${clock(view.left_local)}${view.signed_out_by ? ` by ${view.signed_out_by}` : ''}` : 'No'}</dd></div>
          <div><dt className="muted small">Badge and vehicle</dt><dd>{[view.badge_number && `Badge ${view.badge_number}`, view.vehicle_reg].filter(Boolean).join(', ') || 'None'}</dd></div>
          <div><dt className="muted small">Safety briefing</dt><dd>{view.safety_confirmed ? 'Confirmed' : 'No'}</dd></div>
          <div><dt className="muted small">NDA</dt><dd>{view.nda_signed ? 'Signed' : 'No'}</dd></div>
          {view.notes && <div style={{ gridColumn: '1 / -1' }}><dt className="muted small">Notes</dt><dd style={{ whiteSpace: 'pre-wrap' }}>{view.notes}</dd></div>}
        </dl>
      ) : (
        <form id="visitor-form" className="form-grid" onSubmit={submit}>
          <label style={{ gridColumn: '1 / -1' }}>Visitor name<input required autoFocus maxLength={120} placeholder="Full name" value={form.visitor_name} onChange={(e) => set({ visitor_name: e.target.value })} /></label>
          <label style={{ gridColumn: '1 / -1' }}>Company<input maxLength={120} placeholder="Optional" value={form.company} onChange={(e) => set({ company: e.target.value })} /></label>
          <label>Phone<input type="tel" maxLength={40} value={form.phone} onChange={(e) => set({ phone: e.target.value })} /></label>
          <label>Email<input type="email" maxLength={200} value={form.email} onChange={(e) => set({ email: e.target.value })} /></label>
          <label>Purpose
            <select value={form.purpose} onChange={(e) => set({ purpose: e.target.value })}>
              {Object.entries(PURPOSES).map(([k, x]) => <option key={k} value={k}>{x}</option>)}
            </select>
          </label>
          <label>Here to see
            <select value={form.host_employee_id} required={form.purpose !== 'delivery' && desk && !form.host_user_id} onChange={(e) => set({ host_employee_id: e.target.value, host_user_id: '' })}>
              {desk ? <option value="">{form.purpose === 'delivery' ? 'Nobody in particular' : form.host_user_id && view?.host ? view.host : 'Choose a host'}</option>
                : <option value="">{hosts.length ? 'Choose' : 'Me'}</option>}
              {hosts.map((h) => <option key={h.id} value={h.id}>{h.name}{h.is_me ? ' (me)' : ''}{h.job_title ? `, ${h.job_title}` : ''}</option>)}
            </select>
          </label>
          {!walkIn && (
            <>
              <label>Expected day<input type="date" required min={view ? undefined : data.today} value={form.expected_date} onChange={(e) => set({ expected_date: e.target.value })} /></label>
              <label>Expected time<input type="time" step={300} value={form.expected_time} onChange={(e) => set({ expected_time: e.target.value })} /></label>
            </>
          )}
          {(desk || form.vehicle_reg) && (
            <>
              <label>Badge number<input maxLength={40} placeholder="V-12" value={form.badge_number} onChange={(e) => set({ badge_number: e.target.value })} /></label>
              <label>Vehicle registration<input maxLength={20} value={form.vehicle_reg} onChange={(e) => set({ vehicle_reg: e.target.value })} /></label>
            </>
          )}
          {!desk && !form.vehicle_reg && (
            <label style={{ gridColumn: '1 / -1' }}>Vehicle registration<input maxLength={20} placeholder="If they are parking on site" value={form.vehicle_reg} onChange={(e) => set({ vehicle_reg: e.target.value })} /></label>
          )}
          <label style={{ gridColumn: '1 / -1' }}>Notes<textarea rows={2} maxLength={2000} placeholder="Optional, for example access needs or what they are bringing" value={form.notes} onChange={(e) => set({ notes: e.target.value })} /></label>
          {walkIn && <Agreements st={st} form={form} set={set} />}
          {!desk && <p className={s.hint} style={{ gridColumn: '1 / -1' }}>You are the host. Reception signs your visitor in when they arrive.</p>}
        </form>
      )}
    </Drawer>
  );
}

function Agreements({ st, form, set }: { st: any; form: any; set: (patch: any) => void }) {
  if (!st.require_safety && !st.require_nda) return null;
  return (
    <div style={{ gridColumn: '1 / -1', display: 'grid', gap: 8 }}>
      {st.require_safety && (
        <>
          {st.safety_text && <p className={s.agreement}>{st.safety_text}</p>}
          <label className={s.checks}><span><input type="checkbox" checked={!!form.safety_confirmed} onChange={(e) => set({ safety_confirmed: e.target.checked })} /> The visitor has had the safety briefing</span></label>
        </>
      )}
      {st.require_nda && (
        <>
          {st.nda_text && <p className={s.agreement}>{st.nda_text}</p>}
          <label className={s.checks}><span><input type="checkbox" checked={!!form.nda_signed} onChange={(e) => set({ nda_signed: e.target.checked })} /> The visitor has signed the NDA</span></label>
        </>
      )}
    </div>
  );
}

function SignInDrawer({ visitor, data, busy, onClose, onSave }: { visitor: any; data: any; busy: boolean; onClose: () => void; onSave: (payload: any) => void }) {
  const st = data.settings;
  const [form, setForm] = useState<any>({ badge_number: visitor.badge_number || '', vehicle_reg: visitor.vehicle_reg || '', safety_confirmed: visitor.safety_confirmed, nda_signed: visitor.nda_signed });
  const set = (patch: any) => setForm((f: any) => ({ ...f, ...patch }));
  const missing = (st.require_safety && !form.safety_confirmed) || (st.require_nda && !form.nda_signed);
  return (
    <Drawer open title={`Sign in ${visitor.visitor_name}`} subtitle={[who(visitor), visitor.host ? `to see ${visitor.host}` : ''].filter(Boolean).join(' · ')} onClose={onClose}
      footer={<><button type="button" onClick={onClose}>Cancel</button><button className="primary" form="visitor-sign-in" disabled={busy || missing}>Sign in</button></>}>
      <form id="visitor-sign-in" className="form-grid" onSubmit={(e) => { e.preventDefault(); onSave(form); }}>
        <label>Badge number<input autoFocus maxLength={40} placeholder="V-12" value={form.badge_number} onChange={(e) => set({ badge_number: e.target.value })} /></label>
        <label>Vehicle registration<input maxLength={20} value={form.vehicle_reg} onChange={(e) => set({ vehicle_reg: e.target.value })} /></label>
        <Agreements st={st} form={form} set={set} />
      </form>
    </Drawer>
  );
}

function SettingsDrawer({ data, busy, act, onClose }: { data: any; busy: boolean; act: (work: () => Promise<any>, done?: (r: any) => void) => Promise<any>; onClose: () => void }) {
  const st = data.settings;
  const [form, setForm] = useState<any>({
    require_safety: st.require_safety, safety_text: st.safety_text || '', require_nda: st.require_nda, nda_text: st.nda_text || '',
    closing_time: st.closing_time, time_zone: st.time_zone_set ? st.time_zone : (st.time_zone === 'UTC' ? timeZone() : st.time_zone),
    reception_user_ids: st.reception_user_ids || [],
  });
  const set = (patch: any) => setForm((f: any) => ({ ...f, ...patch }));
  const toggle = (id: string) => set({ reception_user_ids: form.reception_user_ids.includes(id) ? form.reception_user_ids.filter((x: string) => x !== id) : [...form.reception_user_ids, id] });
  const others = data.people.filter((p: any) => p.role !== 'owner' && p.role !== 'admin');
  const save = (event: FormEvent) => {
    event.preventDefault();
    act(() => rpc('hr', 'visitor_settings_save', { p_data: form }), () => { onClose(); toast.success('Visitor settings saved'); });
  };
  return (
    <Drawer open title="Visitor settings" subtitle="Agreements, closing time and who works reception" onClose={onClose}
      footer={<><button type="button" onClick={onClose}>Cancel</button><button className="primary" form="visitor-settings" disabled={busy}>Save settings</button></>}>
      <form id="visitor-settings" className="form-grid" onSubmit={save}>
        <label className={s.checks} style={{ gridColumn: '1 / -1' }}><span><input type="checkbox" checked={form.require_safety} onChange={(e) => set({ require_safety: e.target.checked })} /> Visitors must confirm the safety briefing</span></label>
        {form.require_safety && <label style={{ gridColumn: '1 / -1' }}>Safety briefing<textarea rows={3} maxLength={4000} placeholder="Fire exits, assembly point, PPE and who to tell if something goes wrong" value={form.safety_text} onChange={(e) => set({ safety_text: e.target.value })} /></label>}
        <label className={s.checks} style={{ gridColumn: '1 / -1' }}><span><input type="checkbox" checked={form.require_nda} onChange={(e) => set({ require_nda: e.target.checked })} /> Visitors must sign an NDA</span></label>
        {form.require_nda && <label style={{ gridColumn: '1 / -1' }}>NDA wording<textarea rows={3} maxLength={4000} placeholder="Optional summary shown at sign-in" value={form.nda_text} onChange={(e) => set({ nda_text: e.target.value })} /></label>}
        <label>Closing time<input type="time" required value={form.closing_time} onChange={(e) => set({ closing_time: e.target.value })} /></label>
        <label>Office time zone<input placeholder="Europe/London" value={form.time_zone} onChange={(e) => set({ time_zone: e.target.value })} /></label>
        <fieldset style={{ gridColumn: '1 / -1', border: 0, padding: 0, margin: 0 }}>
          <legend className="small" style={{ fontWeight: 600, marginBottom: 6 }}>Reception</legend>
          {others.length === 0 ? <p className={s.hint}>Owners and admins can already sign visitors in. Invite more people to give them reception.</p> : (
            <div className={s.checks}>
              {others.map((p: any) => <label key={p.id}><input type="checkbox" checked={form.reception_user_ids.includes(p.id)} onChange={() => toggle(p.id)} />{p.name}</label>)}
            </div>
          )}
          <p className={s.hint}>Reception signs visitors in and out and sees every visitor. Owners and admins always can.</p>
        </fieldset>
      </form>
    </Drawer>
  );
}
