import { FormEvent, useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import HrNav from '@/components/HrNav';
import Modal from '@/components/Modal';
import { amount } from '@/components/ShopNav';
import { toast } from '@/components/Toast';
import { LoadState, QrCode, Tabs, when } from '@/components/SectorKit';
import { Alerts, ClientLinks, here, Licences, PayRules, SiteAreas } from '@/components/SecurityExtra';
import { rpc } from '@/lib/db';
import { isNativeApp } from '@/lib/native';
import { placeProblem } from '@/lib/qrAttendance';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function HrSecurity() {
  return <AppShell><SecurityApp /></AppShell>;
}

type View = 'roster' | 'sites' | 'patrols' | 'incidents' | 'areas' | 'alerts' | 'licences' | 'pay' | 'clients';

function SecurityApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [view, setView] = useState<View>('roster');
  const load = useCallback(async () => {
    try { setData(await rpc('hr', 'sg_overview', { p_from: null, p_to: null })); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);
  const open = data?.incidents.filter((i: any) => i.status === 'open').length || 0;
  return (
    <div className="stack">
      <HrNav />
      <div className="page-head"><div><h1>Guarding</h1><p className="muted">Sites and their clients, guard shifts, patrol checkpoints and incidents. Guards check in and out here; worked hours go to Attendance and are billed to the client per guard-hour.</p></div></div>
      <LoadState error={error} data={data} reload={load} what="Guarding">
        {data && <>
          <div className="stats">
            <div className="card"><span className="muted small">Sites</span><strong>{data.sites.length}</strong></div>
            <div className="card"><span className="muted small">On duty now</span><strong>{data.shifts.filter((s: any) => s.checked_in_at && !s.checked_out_at).length}</strong></div>
            <div className="card"><span className="muted small">Open incidents</span><strong className={open ? 'error' : ''}>{open}</strong></div>
            <div className="card"><span className="muted small">Hours not yet billed</span><strong>{data.sites.reduce((n: number, s: any) => n + Number(s.unbilled_hours), 0).toFixed(2)}</strong></div>
          </div>
          <Tabs panelId="security-panel" label="Guarding" value={view} onChange={setView} tabs={[['roster', 'Shifts'], ['sites', 'Sites and billing'], ['areas', 'Check-in areas'], ['patrols', 'Patrols'], ['alerts', 'Missed patrols'], ['incidents', `Incidents (${open})`], ['licences', 'Licences'], ['pay', 'Overtime and night pay'], ['clients', 'Client portal']]} />
          <div role="tabpanel" id="security-panel" aria-labelledby={`security-panel-tab-${view}`}>
            {view === 'roster' && <Roster data={data} onDone={load} />}
            {view === 'sites' && <Sites data={data} onDone={load} />}
            {view === 'patrols' && <Patrols data={data} onDone={load} />}
            {view === 'incidents' && <Incidents data={data} onDone={load} />}
            {view === 'areas' && <SiteAreas sites={data.sites} canManage={data.can_manage} onDone={load} />}
            {view === 'alerts' && <Alerts />}
            {view === 'licences' && <Licences />}
            {view === 'pay' && <PayRules />}
            {view === 'clients' && <ClientLinks />}
          </div>
        </>}
      </LoadState>
    </div>
  );
}

const local = (d: Date) => new Date(d.getTime() - d.getTimezoneOffset() * 60000).toISOString().slice(0, 16);

function Roster({ data, onDone }: { data: any; onDone: () => void }) {
  const start = new Date(); start.setHours(start.getHours() + 1, 0, 0, 0);
  const [f, setF] = useState({ site: data.sites[0]?.id || '', guard: data.guards[0]?.id || '', from: local(start), to: local(new Date(start.getTime() + 8 * 3600000)), note: '' });
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const add = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('hr', 'sg_shift_save', { p_site: f.site, p_employee: f.guard, p_starts: new Date(f.from).toISOString(), p_ends: new Date(f.to).toISOString(), p_note: f.note }); toast.success('Shift added'); setProblem(''); onDone(); } catch (err: any) { setProblem(err.message); }
    });
  };
  const clock = (id: string, action: string) => run(async () => {
    const pos = await here();
    try {
      const override = !!data.can_manage; // owners and admins may check a guard in from anywhere; it is recorded
      await rpc('hr', 'sg_clock_geo', { p_shift: id, p_action: action, p_lat: pos?.lat ?? null, p_lng: pos?.lng ?? null, p_accuracy: pos?.accuracy ?? null, p_override: override });
      toast.success(action === 'in' ? 'Checked in' : 'Checked out, hours sent to Attendance'); onDone();
    } catch (err: any) {
      const needsPlace = !pos && isNativeApp() && /^Allow location/.test(err.message);  // app versions from before the app could ask have nothing to allow
      toast.error(err.message, needsPlace ? { detail: placeProblem(true, 'blocked'), duration: 20000 } : undefined);
    }
  });
  const remove = async (id: string) => { if ((await confirmDialog('Remove this shift?'))) run(async () => { try { await rpc('hr', 'sg_shift_remove', { p_shift: id }); onDone(); } catch (err: any) { toast.error(err.message); } }); };
  return (
    <div className="stack">
      {data.can_manage && (
        <section className="card">
          <h2>Add a shift</h2>
          {data.sites.length === 0 || data.guards.length === 0 ? <p className="muted">Add a site, and your guards as people in HR, first.</p> : (
            <form onSubmit={add} className="form-grid">
              <label>Site<select value={f.site} onChange={(e) => setF({ ...f, site: e.target.value })}>{data.sites.map((s: any) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></label>
              <label>Guard<select value={f.guard} onChange={(e) => setF({ ...f, guard: e.target.value })}>{data.guards.map((g: any) => <option key={g.id} value={g.id}>{g.name}</option>)}</select></label>
              <label>Starts<input type="datetime-local" required value={f.from} onChange={(e) => setF({ ...f, from: e.target.value })} /></label>
              <label>Ends<input type="datetime-local" required value={f.to} onChange={(e) => setF({ ...f, to: e.target.value })} /></label>
              <label>Note<input value={f.note} onChange={(e) => setF({ ...f, note: e.target.value })} /></label>
              <div className="form-actions"><button className="primary" disabled={busy}>Add shift</button></div>
            </form>
          )}
          {problem && <p className="error">{problem}</p>}
        </section>
      )}
      <section className="card">
        <p className="muted small">Showing {data.from} to {data.to}.</p>
        {data.shifts.length === 0 ? <EmptyState compact icon="inbox" title="No shifts in this period" /> : (
          <div className="table-wrap"><table>
            <thead><tr><th>Guard</th><th>Site</th><th>Planned</th><th>Actual</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>{data.shifts.map((s: any) => {
              const mine = data.can_manage || s.employee_id === data.me;
              return (
                <tr key={s.id}><td>{s.guard}</td><td>{s.site}</td><td>{when(s.starts_at)}<div className="muted small">to {when(s.ends_at)}</div></td>
                  <td>{s.checked_in_at ? <>{when(s.checked_in_at)}<div className="muted small">{s.checked_out_at ? `to ${when(s.checked_out_at)}` : 'on duty'}</div></> : <span className="muted">Not started</span>}{s.invoice_id && <div className="badge paid">Billed</div>}</td>
                  <td>{mine && !s.checked_in_at && <button type="button" className="small" disabled={busy} onClick={() => clock(s.id, 'in')}>Check in</button>}
                    {mine && s.checked_in_at && !s.checked_out_at && <button type="button" className="small" disabled={busy} onClick={() => clock(s.id, 'out')}>Check out</button>}
                    {data.can_manage && !s.checked_in_at && <button type="button" className="small" disabled={busy} onClick={() => remove(s.id)}>Remove</button>}</td></tr>
              );
            })}</tbody>
          </table></div>
        )}
      </section>
    </div>
  );
}

function Sites({ data, onDone }: { data: any; onDone: () => void }) {
  const [f, setF] = useState({ name: '', address: '', client: data.clients[0]?.id || '', rate: '' });
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const add = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('hr', 'sg_site_save', { p_id: null, p_name: f.name, p_address: f.address, p_customer: f.client, p_rate: Number(f.rate) }); toast.success('Site added'); setF({ ...f, name: '', address: '' }); onDone(); } catch (err: any) { setProblem(err.message); }
    });
  };
  const bill = async (s: any) => {
    if (!(await confirmDialog(`Invoice ${s.client} for ${s.unbilled_hours} guard-hours at ${amount(s.hourly_rate, data.currency)} = ${amount(Number(s.unbilled_hours) * Number(s.hourly_rate), data.currency)}?`))) return;
    run(async () => {
      try { const r = await rpc('hr', 'sg_bill_site', { p_site: s.id, p_to: null, p_confirm: true }); toast.success(`Invoice ${r.invoice_number} issued`, { detail: `${r.hours} hours, ${amount(r.amount, data.currency)}` }); onDone(); } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <div className="stack">
      <section className="card">
        {data.sites.length === 0 ? <EmptyState compact icon="inbox" title="No sites yet" /> : (
          <div className="table-wrap"><table>
            <thead><tr><th>Site</th><th>Client</th><th className="num">Rate per guard-hour</th><th className="num">Worked, not billed</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>{data.sites.map((s: any) => (
              <tr key={s.id}><td>{s.name}<div className="muted small">{s.address || ''}</div></td><td>{s.client}</td><td className="num">{amount(s.hourly_rate, data.currency)}</td><td className="num">{Number(s.unbilled_hours).toFixed(2)} h</td>
                <td>{data.can_manage && Number(s.unbilled_hours) > 0 && <button type="button" className="small" disabled={busy} onClick={() => bill(s)}>Invoice client</button>}</td></tr>
            ))}</tbody>
          </table></div>
        )}
        <p className="muted small">Billing uses checked-in to checked-out time for every finished shift not yet invoiced.</p>
      </section>
      {data.can_manage && (
        <section className="card">
          <h2>Add a site</h2>
          {data.clients.length === 0 ? <p className="muted">Add the client as a customer in Accounting first.</p> : (
            <form onSubmit={add} className="form-grid">
              <label>Name<input required value={f.name} onChange={(e) => setF({ ...f, name: e.target.value })} /></label>
              <label>Address<input value={f.address} onChange={(e) => setF({ ...f, address: e.target.value })} /></label>
              <label>Client<select value={f.client} onChange={(e) => setF({ ...f, client: e.target.value })}>{data.clients.map((c: any) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></label>
              <label>Rate per guard-hour ({data.currency})<input required type="number" step="0.01" min="0" value={f.rate} onChange={(e) => setF({ ...f, rate: e.target.value })} /></label>
              <div className="form-actions"><button className="primary" disabled={busy}>Add site</button></div>
            </form>
          )}
        </section>
      )}
      {problem && <ErrorNotice message={problem} onRetry={() => window.location.reload()} />}
    </div>
  );
}

function Patrols({ data, onDone }: { data: any; onDone: () => void }) {
  const [site, setSite] = useState(data.sites[0]?.id || '');
  const [name, setName] = useState('');
  const [print, setPrint] = useState<any>(null);
  const { busy, run } = useSubmit();
  const origin = typeof window !== 'undefined' ? window.location.origin : '';
  const add = (e: FormEvent) => {
    e.preventDefault();
    run(async () => { try { await rpc('hr', 'sg_checkpoint_add', { p_site: site, p_name: name }); setName(''); toast.success('Checkpoint added'); onDone(); } catch (err: any) { toast.error(err.message); } });
  };
  return (
    <div className="stack">
      <section className="card">
        <h2>Checkpoints</h2>
        <p className="muted small">Print each checkpoint&rsquo;s QR and fix it on site. A guard scans it with their phone camera; it opens ErpJoy and logs the patrol under their name.</p>
        {data.sites.map((s: any) => (
          <div key={s.id}>
            <h3>{s.name}</h3>
            {s.checkpoints.length === 0 ? <p className="muted small">No checkpoints</p> : (
              <ul>{s.checkpoints.map((k: any) => <li key={k.id}>{k.name} · {k.code} · last scan {k.last_scan ? when(k.last_scan) : 'never'} <button type="button" className="small" onClick={() => setPrint({ ...k, site: s.name })}>Show QR</button></li>)}</ul>
            )}
          </div>
        ))}
        {data.can_manage && data.sites.length > 0 && (
          <form onSubmit={add} className="form-grid">
            <label>Site<select value={site} onChange={(e) => setSite(e.target.value)}>{data.sites.map((s: any) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></label>
            <label>Checkpoint<input required value={name} onChange={(e) => setName(e.target.value)} placeholder="Back gate" /></label>
            <div className="form-actions"><button disabled={busy}>Add checkpoint</button></div>
          </form>
        )}
      </section>
      <section className="card">
        <h2>Recent scans</h2>
        {data.scans.length === 0 ? <EmptyState compact icon="inbox" title="No patrol scans yet" /> : (
          <div className="table-wrap"><table>
            <thead><tr><th>When</th><th>Site</th><th>Checkpoint</th><th>Guard</th><th>Note</th></tr></thead>
            <tbody>{data.scans.map((x: any) => <tr key={x.id}><td>{when(x.scanned_at)}</td><td>{x.site}</td><td>{x.checkpoint}</td><td>{x.guard || <span className="muted">Not linked to a person</span>}</td><td>{x.note || ''}</td></tr>)}</tbody>
          </table></div>
        )}
      </section>
      {print && (
        <Modal title={`${print.site}: ${print.name}`} onClose={() => setPrint(null)}>
          <div style={{ textAlign: 'center' }}>
            <QrCode value={`${origin}/dashboard/hr/patrol?c=${print.code}`} size={240} />
            <p><strong>{print.name}</strong> · {print.code}</p>
            <button type="button" onClick={() => window.print()}>Print</button>
          </div>
        </Modal>
      )}
    </div>
  );
}

function Incidents({ data, onDone }: { data: any; onDone: () => void }) {
  const [f, setF] = useState({ site: data.sites[0]?.id || '', severity: 'low', title: '', details: '' });
  const [closing, setClosing] = useState<any>(null);
  const [note, setNote] = useState('');
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const add = (e: FormEvent) => {
    e.preventDefault();
    run(async () => { try { await rpc('hr', 'sg_incident', { p_site: f.site, p_severity: f.severity, p_title: f.title, p_details: f.details, p_occurred: null }); toast.success('Incident reported'); setF({ ...f, title: '', details: '' }); onDone(); } catch (err: any) { setProblem(err.message); } });
  };
  return (
    <div className="stack">
      <section className="card">
        <h2>Report an incident</h2>
        <form onSubmit={add}>
          <div className="form-grid">
            <label>Site<select value={f.site} onChange={(e) => setF({ ...f, site: e.target.value })}>{data.sites.map((s: any) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></label>
            <label>How serious<select value={f.severity} onChange={(e) => setF({ ...f, severity: e.target.value })}><option value="low">Low</option><option value="medium">Medium</option><option value="high">High</option></select></label>
            <label style={{ gridColumn: '1 / -1' }}>What happened<input required value={f.title} onChange={(e) => setF({ ...f, title: e.target.value })} /></label>
            <label style={{ gridColumn: '1 / -1' }}>Details<textarea rows={3} value={f.details} onChange={(e) => setF({ ...f, details: e.target.value })} /></label>
          </div>
          {problem && <p className="error">{problem}</p>}
          <div className="form-actions"><button className="primary" disabled={busy || !f.site}>Report</button></div>
        </form>
      </section>
      <section className="card">
        {data.incidents.length === 0 ? <EmptyState compact icon="paid" title="No incidents" /> : (
          <div className="table-wrap"><table>
            <thead><tr><th>When</th><th>Site</th><th>What</th><th>Severity</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>{data.incidents.map((i: any) => (
              <tr key={i.id}><td>{when(i.occurred_at)}</td><td>{i.site}</td><td>{i.title}<div className="muted small">{i.details || ''}</div>{i.closed_note && <div className="muted small">Closed: {i.closed_note}</div>}</td>
                <td><span className={`badge ${i.severity === 'high' ? 'overdue' : i.severity === 'medium' ? 'pending' : ''}`}>{i.severity}</span></td><td>{i.status === 'open' ? 'Open' : 'Closed'}</td>
                <td>{data.can_manage && i.status === 'open' && <button type="button" className="small" onClick={() => { setClosing(i); setNote(''); }}>Close</button>}</td></tr>
            ))}</tbody>
          </table></div>
        )}
      </section>
      {closing && (
        <Modal title={`Close: ${closing.title}`} onClose={() => setClosing(null)}>
          <label>What was done<textarea rows={3} value={note} onChange={(e) => setNote(e.target.value)} /></label>
          <div className="form-actions"><button type="button" className="primary" disabled={busy} onClick={() => run(async () => { try { await rpc('hr', 'sg_incident_close', { p_id: closing.id, p_note: note }); setClosing(null); onDone(); } catch (err: any) { toast.error(err.message); } })}>Close incident</button></div>
        </Modal>
      )}
    </div>
  );
}
