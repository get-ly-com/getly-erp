import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import SchedulerNav from '@/components/SchedulerNav';
import { amount } from '@/components/ShopNav';
import { toast } from '@/components/Toast';
import { CaseMemorial, CasePapers } from '@/components/FuneralExtra';
import { LoadState, MethodSelect, when } from '@/components/SectorKit';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import Icon from '@/components/Icon';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import s from '@/styles/scheduler.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function SchedulerFuneral() {
  return <AppShell><FuneralApp /></AppShell>;
}

const STATUS: Record<string, string> = { open: 'Arranging', invoiced: 'Invoiced', closed: 'Closed' };

function FuneralApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [openCase, setOpenCase] = useState<string | null>(null);
  const [adding, setAdding] = useState(false);
  const [pkg, setPkg] = useState<any>(null);
  const load = useCallback(async () => {
    try { setData(await rpc('scheduler', 'fn_overview')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);
  const current = data?.cases.find((c: any) => c.id === openCase);
  const [query, setQuery] = useState('');
  const [show, setShow] = useState<'all' | 'open' | 'invoiced' | 'closed'>('all');
  const cases: any[] = data?.cases || [];
  const countOf = (st: string) => cases.filter((c) => c.status === st).length;
  const needle = query.trim().toLowerCase();
  const shown = cases.filter((c) => (show === 'all' || c.status === show)
    && (!needle || `${c.number} ${c.deceased_name} ${c.family_contact} ${c.venue || ''}`.toLowerCase().includes(needle)));
  const clearFilters = () => { setQuery(''); setShow('all'); };
  const soon = Date.now() + 3 * 86400000;
  const urgent = cases.filter((c) => c.status === 'open' && c.service_at && new Date(c.service_at).getTime() <= soon
    && new Date(c.service_at).getTime() >= Date.now() - 86400000 && c.tasks.some((t: any) => !t.done_at));
  const owing = cases.filter((c) => Number(c.owed) > 0);
  const owedTotal = owing.reduce((sum, c) => sum + Number(c.owed), 0);
  const next = cases.filter((c) => c.status === 'open' && c.service_at && new Date(c.service_at).getTime() >= Date.now())
    .sort((a, b) => String(a.service_at).localeCompare(String(b.service_at)))[0];
  return (
    <div className="stack">
      <SchedulerNav />
      <div className="page-head">
        <div><h1>Funeral cases</h1><p className="muted">One case per family: the service, the arrangements checklist and the charges. Invoice the family when the arrangements are agreed.</p></div>
        <div className="form-actions">
          <Link className="button" href="/dashboard/scheduler/funeral-planning">Plans, calendar and plots</Link>
          {data?.can_manage && <button type="button" onClick={() => setPkg({ name: '', lines: [{ description: '', unit_price: '' }], checklist: '' })}>Add a package</button>}
          <button type="button" className="primary" onClick={() => setAdding(true)} disabled={!data}>New case</button>
        </div>
      </div>
      <LoadState error={error} data={data} reload={load} what="Cases">
        {data && (<>
          {(urgent.length > 0 || owing.length > 0) && (
            <section className={s.attention} aria-labelledby="fn-attention">
              <h2 id="fn-attention"><Icon name="warn" size={16} />Needs attention</h2>
              <ul>
                {urgent.map((c) => (
                  <li key={c.id}><button type="button" className="link" onClick={() => setOpenCase(c.id)}>Case #{c.number}, {c.deceased_name}</button>: service {when(c.service_at)}, {c.tasks.filter((t: any) => !t.done_at).length} arrangements still open</li>
                ))}
                {owing.length > 0 && <li><span className={s.num}>{amount(owedTotal, data.currency)}</span> still owed on {owing.length === 1 ? '1 invoiced case' : `${owing.length} invoiced cases`}.</li>}
              </ul>
            </section>
          )}
          <p className={s.headline}>{next ? <>Next service: {when(next.service_at)}, {next.deceased_name}{next.venue ? ` at ${next.venue}` : ''}.</> : 'No services booked ahead.'}</p>
          <div className="stats">
            <Stat label="Being arranged" value={<span className={s.num}>{countOf('open')}</span>} />
            <Stat label="Services in the next 3 days" value={<span className={s.num}>{urgent.length}</span>} tone={urgent.length ? 'warn' : undefined} note="with arrangements open" />
            <Stat label="Owed by families" value={<span className={s.num}>{amount(owedTotal, data.currency)}</span>} tone={owedTotal > 0 ? 'warn' : 'good'} />
            <Stat label="Packages" value={<span className={s.num}>{data.packages.length}</span>} />
          </div>
          <section className="card">
            {data.cases.length > 0 && (
              <div className={`${s.searchRow} ${s.phoneTargets}`} role="search">
                <input type="search" aria-label="Search cases by number, name, family or venue" placeholder="Search cases" value={query} onChange={(e) => setQuery(e.target.value)} />
                <Segmented label="Status" value={show} onChange={setShow} options={[
                  { value: 'all', label: `All (${cases.length})` }, { value: 'open', label: `Arranging (${countOf('open')})` },
                  { value: 'invoiced', label: `Invoiced (${countOf('invoiced')})` }, { value: 'closed', label: `Closed (${countOf('closed')})` }
                ]} />
                {(needle || show !== 'all') && <button type="button" className="link" onClick={clearFilters}>Clear filters</button>}
              </div>
            )}
            <p className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'case' : 'cases'} shown</p>
            {data.cases.length === 0 ? <EmptyState compact icon="inbox" title="No cases yet" line={data.packages.length ? 'Start a case when a family calls.' : 'Add a package of your usual services first, then start a case.'}
              action={{ label: 'New case', onClick: () => setAdding(true) }} /> : shown.length === 0 ? (
              <EmptyState compact icon="search" title="No cases match" action={{ label: 'Clear filters', onClick: clearFilters }} />
            ) : (
              <div className="table-wrap"><table>
                <thead><tr><th>Case</th><th>Deceased</th><th className={s.hidePhone}>Family contact</th><th>Service</th><th className={s.hidePhone}>Checklist</th><th className={`num ${s.hidePhone}`}>Total</th><th>Status</th></tr></thead>
                <tbody>{shown.map((c: any) => {
                  const done = c.tasks.filter((t: any) => t.done_at).length;
                  return (
                    <tr key={c.id} onClick={() => setOpenCase(c.id)} style={{ cursor: 'pointer' }}>
                      <td><button type="button" className="link" aria-label={`Open case ${c.number}, ${c.deceased_name}`} onClick={(e) => { e.stopPropagation(); setOpenCase(c.id); }}>#{c.number}</button></td><td className="wrap">{c.deceased_name}</td><td className={`wrap ${s.hidePhone}`}>{c.family_contact}<div className="muted small">{c.phone || ''}</div></td>
                      <td>{c.service_at ? when(c.service_at) : <span className="muted">Not set</span>}<div className="muted small">{c.venue || ''}</div></td>
                      <td className={s.hidePhone}>{done} of {c.tasks.length}{done < c.tasks.length ? '' : ' (done)'}</td><td className={`num ${s.hidePhone}`}>{amount(c.total, data.currency)}</td>
                      <td><span className={`badge ${c.status === 'open' ? 'pending' : 'paid'}`}>{STATUS[c.status]}</span>{c.owed > 0 && <div className="muted small">{amount(c.owed, data.currency)} owed</div>}</td>
                    </tr>
                  );
                })}</tbody>
              </table></div>
            )}
          </section>
        </>)}
      </LoadState>
      {adding && <NewCase packages={data.packages} onClose={() => setAdding(false)} onSaved={(id) => { setAdding(false); load().then(() => setOpenCase(id)); }} />}
      {current && <CaseView c={current} currency={data.currency} onClose={() => setOpenCase(null)} onChanged={load} />}
      {pkg && <PackageForm pkg={pkg} onClose={() => setPkg(null)} onSaved={() => { setPkg(null); load(); }} />}
    </div>
  );
}

function NewCase({ packages, onClose, onSaved }: { packages: any[]; onClose: () => void; onSaved: (id: string) => void }) {
  const [f, setF] = useState<any>({ deceased_name: '', date_of_death: '', family_contact: '', phone: '', email: '', service_at: '', venue: '', package_id: packages[0]?.id || '', notes: '' });
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string) => (e: any) => setF({ ...f, [k]: e.target.value });
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { const c = await rpc('scheduler', 'fn_case_open', { p_data: { ...f, service_at: f.service_at ? new Date(f.service_at).toISOString() : '' } }); toast.success(`Case #${c.number} opened`); onSaved(c.id); } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title="New case" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name of the deceased<input required value={f.deceased_name} onChange={set('deceased_name')} /></label>
          <label>Date of death<input type="date" value={f.date_of_death} onChange={set('date_of_death')} /></label>
          <label>Family contact<input required value={f.family_contact} onChange={set('family_contact')} /></label>
          <label>Phone<input value={f.phone} onChange={set('phone')} /></label>
          <label>Email<input type="email" value={f.email} onChange={set('email')} /></label>
          <label>Service date and time<input type="datetime-local" value={f.service_at} onChange={set('service_at')} /></label>
          <label>Venue<input value={f.venue} onChange={set('venue')} /></label>
          <label>Package<select value={f.package_id} onChange={set('package_id')}><option value="">No package</option>{packages.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label>
          <label style={{ gridColumn: '1 / -1' }}>Notes<textarea value={f.notes} onChange={set('notes')} rows={2} /></label>
        </div>
        {problem && <p className="error" role="alert">{problem}</p>}
        <div className="form-actions"><button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Opening…' : 'Open case'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function CaseView({ c, currency, onClose, onChanged }: { c: any; currency: string; onClose: () => void; onChanged: () => void }) {
  const [task, setTask] = useState('');
  const [line, setLine] = useState({ description: '', quantity: '1', unit_price: '' });
  const [deposit, setDeposit] = useState('');
  const [method, setMethod] = useState('bank');
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const call = (fn: string, args: any, ok?: string) => run(async () => {
    try { await rpc('scheduler', fn, { p_case: c.id, ...args }); if (ok) toast.success(ok); setProblem(''); onChanged(); } catch (err: any) { setProblem(err.message); }
  });
  const invoice = async () => {
    if (!(await confirmDialog(`Invoice ${c.family_contact} for ${amount(c.total, currency)}${Number(deposit) ? ` and record a deposit of ${amount(deposit, currency)}` : ''}?`))) return;
    call('fn_case_invoice', { p_deposit: Number(deposit || 0), p_method: method, p_confirm: true }, 'Invoice issued');
  };
  return (
    <Modal title={`Case #${c.number}: ${c.deceased_name}`} onClose={onClose}>
      <p className="muted">{c.family_contact}{c.phone ? `, ${c.phone}` : ''} · {c.service_at ? when(c.service_at) : 'service not set'}{c.venue ? ` at ${c.venue}` : ''}{c.package ? ` · ${c.package}` : ''}</p>
      <h3>Arrangements</h3>
      <ul className="stack">{c.tasks.map((t: any) => (
        <li key={t.id}><label className="check"><input type="checkbox" checked={!!t.done_at} disabled={busy} onChange={(e) => call('fn_task', { p_task: t.id, p_title: null, p_done: e.target.checked })} /> {t.title}{t.done_at && <span className="muted small"> · {when(t.done_at)}</span>}</label></li>
      ))}</ul>
      <form className="form-grid" onSubmit={(e) => { e.preventDefault(); call('fn_task', { p_task: null, p_title: task, p_done: false }); setTask(''); }}>
        <label>Add a task<input value={task} onChange={(e) => setTask(e.target.value)} placeholder="Order flowers" /></label>
        <div className="form-actions"><button disabled={busy || !task} aria-busy={busy}>Add</button></div>
      </form>
      <h3>Charges</h3>
      <div className="table-wrap"><table>
        <thead><tr><th>Item</th><th className="num">Qty</th><th className="num">Price</th><th className="num">Total</th><th /></tr></thead>
        <tbody>{c.lines.map((l: any) => (
          <tr key={l.id}><td>{l.description}</td><td className="num">{Number(l.quantity)}</td><td className="num">{amount(l.unit_price, currency)}</td><td className="num">{amount(Number(l.quantity) * Number(l.unit_price), currency)}</td>
            <td>{c.status === 'open' && <button type="button" className="small" disabled={busy} aria-label={`Remove ${l.description}`} onClick={async () => (await confirmDialog(`Remove "${l.description}" from the charges?`)) && call('fn_line', { p_line: l.id, p_description: null, p_quantity: null, p_unit_price: null }, 'Charge removed')}>Remove</button>}</td></tr>
        ))}<tr><td colSpan={3}><strong>Total</strong></td><td className="num"><strong>{amount(c.total, currency)}</strong></td><td /></tr></tbody>
      </table></div>
      {c.status === 'open' && (
        <>
          <form className="form-grid" onSubmit={(e) => { e.preventDefault(); call('fn_line', { p_line: null, p_description: line.description, p_quantity: Number(line.quantity), p_unit_price: Number(line.unit_price) }); setLine({ description: '', quantity: '1', unit_price: '' }); }}>
            <label>Charge<input value={line.description} onChange={(e) => setLine({ ...line, description: e.target.value })} /></label>
            <label>Qty<input type="number" min="0.01" step="0.01" value={line.quantity} onChange={(e) => setLine({ ...line, quantity: e.target.value })} /></label>
            <label>Price<input type="number" min="0" step="0.01" value={line.unit_price} onChange={(e) => setLine({ ...line, unit_price: e.target.value })} /></label>
            <div className="form-actions"><button disabled={busy || !line.description} aria-busy={busy}>Add charge</button></div>
          </form>
          <div className="form-grid">
            <label>Deposit taken now ({currency})<input type="number" min="0" step="0.01" value={deposit} onChange={(e) => setDeposit(e.target.value)} placeholder="0" /></label>
            {Number(deposit) > 0 && <MethodSelect value={method} onChange={setMethod} />}
          </div>
        </>
      )}
      <CasePapers caseId={c.id} />
      <CaseMemorial caseId={c.id} />
      {c.plan_id && <p className="muted small">This case comes from a pre-need plan. The money held on the plan pays the invoice first.</p>}
      {c.invoice_number && <p>Invoice {c.invoice_number} · {amount(c.owed, currency)} still owed. Take later payments in Accounting, Invoices.</p>}
      {problem && <p className="error" role="alert">{problem}</p>}
      <div className="form-actions">
        {c.status === 'open' && <button type="button" className="primary" disabled={busy || Number(c.total) <= 0} aria-busy={busy} onClick={invoice}>{busy ? 'Working…' : 'Invoice the family'}</button>}
        {c.status === 'invoiced' && <button type="button" disabled={busy} onClick={async () => (await confirmDialog(`Close case #${c.number}?`)) && call('fn_case_close', {}, 'Case closed')}>Close case</button>}
        <button type="button" onClick={onClose}>Close</button>
      </div>
    </Modal>
  );
}

function PackageForm({ pkg, onClose, onSaved }: { pkg: any; onClose: () => void; onSaved: () => void }) {
  const [name, setName] = useState(pkg.name);
  const [lines, setLines] = useState<any[]>(pkg.lines);
  const [checklist, setChecklist] = useState(pkg.checklist || 'Collect from place of death\nRegister the death and get the certificate\nAgree the service with the family\nBook the venue and officiant\nPrepare the deceased\nArrange flowers and transport');
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('scheduler', 'fn_package_save', { p_id: null, p_name: name, p_lines: lines.filter((l) => l.description).map((l) => ({ description: l.description, quantity: 1, unit_price: Number(l.unit_price || 0) })), p_checklist: checklist.split('\n').map((s: string) => s.trim()).filter(Boolean) });
        toast.success('Package saved'); onSaved();
      } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title="Service package" onClose={onClose}>
      <form onSubmit={submit}>
        <label>Name<input required value={name} onChange={(e) => setName(e.target.value)} placeholder="Traditional burial" /></label>
        {lines.map((l, i) => (
          <div className="form-grid" key={i}>
            <label>Item<input value={l.description} onChange={(e) => setLines(lines.map((x, j) => (j === i ? { ...x, description: e.target.value } : x)))} placeholder="Coffin" /></label>
            <label>Price<input type="number" min="0" step="0.01" value={l.unit_price} onChange={(e) => setLines(lines.map((x, j) => (j === i ? { ...x, unit_price: e.target.value } : x)))} /></label>
          </div>
        ))}
        <button type="button" className="small" onClick={() => setLines([...lines, { description: '', unit_price: '' }])}>Add an item</button>
        <label>Checklist, one task per line<textarea rows={6} value={checklist} onChange={(e) => setChecklist(e.target.value)} /></label>
        <p className="muted small">The checklist is your own. The registration and permit papers for your country are listed separately on each case.</p>
        {problem && <p className="error" role="alert">{problem}</p>}
        <div className="form-actions"><button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save package'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
