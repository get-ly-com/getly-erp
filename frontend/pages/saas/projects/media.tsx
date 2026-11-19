import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, ReactNode, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { useCustomers } from '@/components/SubscriptionForms';
import { toast } from '@/components/Toast';
import { parseCsv } from '@/lib/csv';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Media, publishing and film: production budgets, rights and licences, royalties and ad bookings.
export default function Media() {
  return <AppShell><MediaApp /></AppShell>;
}

type Tab = 'productions' | 'rights' | 'royalties' | 'ads';
const TABS: [Tab, string][] = [['productions', 'Productions'], ['rights', 'Rights and licences'], ['royalties', 'Royalties'], ['ads', 'Ad bookings']];
const num = (v: any) => Number(v || 0);
const right = { textAlign: 'right' as const };

function MediaApp() {
  const router = useRouter();
  const [tab, setTab] = useState<Tab>('productions');
  useEffect(() => {
    const q = router.query.tab as Tab;
    if (TABS.some(([k]) => k === q)) setTab(q);
  }, [router.query.tab]);
  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Media</h1>
          <p className="muted">Budgets for each production, the rights you hold and sell, what you owe authors and artists, and the ad space you sell. <Link href="/saas/projects/media-more">More: automatic royalty sales, statements by email, rights search, ad traffic and residuals</Link>.</p>
        </div>
      </div>
      <div className="tabs" role="tablist" aria-label="Media">
        {TABS.map(([key, label]) => (
          <button key={key} type="button" role="tab" aria-selected={tab === key} className={tab === key ? 'active' : ''} onClick={() => setTab(key)}>{label}</button>
        ))}
      </div>
      {tab === 'productions' && <Productions />}
      {tab === 'rights' && <Rights />}
      {tab === 'royalties' && <Royalties />}
      {tab === 'ads' && <Ads />}
    </div>
  );
}

function Field({ label, children }: { label: string; children: ReactNode }) {
  return <label>{label}{children}</label>;
}

// ---------- Productions ----------

function Productions() {
  const [list, setList] = useState<any[] | null>(null);
  const [projects, setProjects] = useState<any[]>([]);
  const [open, setOpen] = useState<string | null>(null);
  const [budgetFor, setBudgetFor] = useState<string | null>(null);
  const [costFor, setCostFor] = useState<string | null>(null);
  const load = () => rpc<any[]>('projects', 'media_productions').then(setList).catch((err) => { toast.error(err.message); setList([]); });
  useEffect(() => {
    load();
    rpc<any[]>('projects', 'list_projects').then((d) => setProjects([...(d || [])].sort((a, b) => String(a.name).localeCompare(String(b.name))))).catch(() => undefined);
  }, []);
  const { run } = useSubmit();
  const removeCost = (id: string) => run(async () => {
    if (!window.confirm('Remove this cost?')) return;
    try { await rpc('projects', 'media_cost_remove', { p_cost: id }); toast.success('Cost removed'); await load(); } catch (err: any) { toast.error(err.message); }
  });

  return (
    <div className="stack">
      <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8 }}>
        <button onClick={() => setCostFor('')}>Add a cost</button>
        <button className="primary" onClick={() => setBudgetFor('')}>Set a department budget</button>
      </div>
      {!list ? <SkeletonTable rows={4} columns={5} /> : list.length === 0 ? (
        <div className="card"><EmptyState icon="projects" title="No production budgets yet" line="Pick a project for each film, show or book, set a budget for each department such as camera, cast or post-production, then add costs as they come in." /></div>
      ) : list.map((p) => {
        const over = num(p.actual) > num(p.budget);
        return (
          <div className="card stack" key={p.id}>
            <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
              <div><strong>{p.name}</strong> <span className="muted">{p.number}</span></div>
              <div className="muted">Budget {money(p.budget)} · Spent {money(p.actual)} · <span className={`badge ${over ? 'danger' : 'success'}`}>{over ? `${money(num(p.actual) - num(p.budget))} over` : `${money(num(p.budget) - num(p.actual))} left`}</span></div>
            </div>
            <div className="table-wrap">
              <table>
                <thead><tr><th>Department</th><th style={right}>Budget</th><th style={right}>Actual</th><th style={right}>Difference</th><th style={right}>Used</th></tr></thead>
                <tbody>{(p.departments || []).map((d: any) => {
                  const diff = num(d.budget) - num(d.actual);
                  return (
                    <tr key={d.department}>
                      <td>{d.department}</td>
                      <td style={right}>{money(d.budget)}</td>
                      <td style={right}>{money(d.actual)}</td>
                      <td style={right}><span className={diff < 0 ? 'badge danger' : ''}>{money(diff)}</span></td>
                      <td style={right}>{num(d.budget) > 0 ? `${Math.round((num(d.actual) / num(d.budget)) * 100)}%` : '—'}</td>
                    </tr>
                  );
                })}</tbody>
              </table>
            </div>
            <div style={{ display: 'flex', gap: 8 }}>
              <button className="link" onClick={() => setOpen(open === p.id ? null : p.id)}>{open === p.id ? 'Hide costs' : `Show ${p.costs.length} costs`}</button>
              <button className="link" onClick={() => setCostFor(p.id)}>Add a cost</button>
              <button className="link" onClick={() => setBudgetFor(p.id)}>Set a budget</button>
            </div>
            {open === p.id && (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Date</th><th>Department</th><th>Supplier</th><th>Note</th><th style={right}>Amount</th><th /></tr></thead>
                  <tbody>{p.costs.map((c: any) => (
                    <tr key={c.id}><td>{formatDate(c.cost_date)}</td><td>{c.department}</td><td>{c.supplier || '—'}</td><td>{c.memo || '—'}</td><td style={right}>{money(c.amount)}</td>
                      <td style={right}><button className="link" onClick={() => removeCost(c.id)}>Remove</button></td></tr>
                  ))}</tbody>
                </table>
              </div>
            )}
          </div>
        );
      })}
      {budgetFor !== null && <BudgetForm projects={projects} project={budgetFor} onClose={() => setBudgetFor(null)} onSaved={load} />}
      {costFor !== null && <CostForm projects={projects} project={costFor} onClose={() => setCostFor(null)} onSaved={load} />}
    </div>
  );
}

function ProjectPick({ projects, value, onChange }: { projects: any[]; value: string; onChange: (v: string) => void }) {
  return (
    <Field label="Production (project)">
      <select required value={value} onChange={(e) => onChange(e.target.value)}>
        <option value="">Choose a project</option>
        {projects.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
      </select>
    </Field>
  );
}

const DEPARTMENTS = ['Development', 'Cast', 'Crew', 'Camera', 'Locations', 'Art and sets', 'Costume', 'Post-production', 'Music', 'Marketing', 'Printing', 'Editorial'];

function BudgetForm({ projects, project, onClose, onSaved }: { projects: any[]; project: string; onClose: () => void; onSaved: () => Promise<any> }) {
  const [form, setForm] = useState({ project, department: '', budget: '' });
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('projects', 'media_budget_set', { p_project: form.project, p_department: form.department, p_budget: Number(form.budget) });
        toast.success('Budget saved');
        await onSaved();
        onClose();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title="Department budget" onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <ProjectPick projects={projects} value={form.project} onChange={(v) => setForm({ ...form, project: v })} />
        <div className="form-grid">
          <Field label="Department"><input list="media-departments" required maxLength={80} value={form.department} onChange={(e) => setForm({ ...form, department: e.target.value })} /></Field>
          <Field label="Budget"><input type="number" min="0" step="0.01" required value={form.budget} onChange={(e) => setForm({ ...form, budget: e.target.value })} /></Field>
        </div>
        <datalist id="media-departments">{DEPARTMENTS.map((d) => <option key={d} value={d} />)}</datalist>
        <p className="muted small">Saving a department that already has a budget replaces it.</p>
        <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8 }}><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save budget</button></div>
      </form>
    </Modal>
  );
}

function CostForm({ projects, project, onClose, onSaved }: { projects: any[]; project: string; onClose: () => void; onSaved: () => Promise<any> }) {
  const [form, setForm] = useState({ project, department: '', amount: '', date: today(), supplier: '', memo: '' });
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form) => (e: any) => setForm({ ...form, [k]: e.target.value });
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('projects', 'media_cost_add', { p_project: form.project, p_department: form.department, p_amount: Number(form.amount), p_date: form.date, p_supplier: form.supplier, p_memo: form.memo });
        toast.success('Cost added');
        await onSaved();
        onClose();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title="Add a production cost" onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <ProjectPick projects={projects} value={form.project} onChange={(v) => setForm({ ...form, project: v })} />
        <div className="form-grid">
          <Field label="Department"><input list="media-departments" required maxLength={80} value={form.department} onChange={set('department')} /></Field>
          <Field label="Amount"><input type="number" min="0.01" step="0.01" required value={form.amount} onChange={set('amount')} /></Field>
        </div>
        <div className="form-grid">
          <Field label="Date"><input type="date" required value={form.date} onChange={set('date')} /></Field>
          <Field label="Supplier"><input maxLength={120} value={form.supplier} onChange={set('supplier')} /></Field>
        </div>
        <Field label="Note"><input maxLength={300} value={form.memo} onChange={set('memo')} /></Field>
        <datalist id="media-departments">{DEPARTMENTS.map((d) => <option key={d} value={d} />)}</datalist>
        <p className="muted small">This tracks the cost against the budget. Enter the supplier&apos;s bill under Spend so it reaches your books.</p>
        <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8 }}><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Add cost</button></div>
      </form>
    </Modal>
  );
}

// ---------- Rights and licences ----------

const STATE: Record<string, [string, string]> = { active: ['Active', 'success'], expiring: ['Ends soon', 'warning'], expired: ['Ended', ''], upcoming: ['Starts later', ''] };

function Rights() {
  const [list, setList] = useState<any[] | null>(null);
  const [editing, setEditing] = useState<any>(null);
  const load = () => rpc<any[]>('projects', 'media_rights_list').then(setList).catch((err) => { toast.error(err.message); setList([]); });
  useEffect(() => { load(); }, []);
  const { busy, run } = useSubmit();
  const invoice = (r: any) => run(async () => {
    if (!window.confirm(`Invoice ${r.party} ${money(r.fee)} for ${r.title}? The invoice is sent and posted to your books.`)) return;
    try { await rpc('projects', 'media_right_invoice', { p_id: r.id }); toast.success('Invoice created', { detail: 'Find it under Accounting, Invoices.' }); await load(); } catch (err: any) { toast.error(err.message); }
  });
  return (
    <div className="stack">
      <div style={{ display: 'flex', justifyContent: 'flex-end' }}><button className="primary" onClick={() => setEditing({ direction: 'out', territory: 'Worldwide', starts_on: today(), exclusive: false })}>New licence</button></div>
      {!list ? <SkeletonTable rows={4} columns={7} /> : list.length === 0 ? (
        <div className="card"><EmptyState icon="docs" title="No rights recorded yet" line="Record the rights you buy in from authors, studios or labels, and the licences you sell, with territory, media and dates. Exclusive licences that overlap are stopped." /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Title</th><th>Type</th><th>Other party</th><th>Territory and media</th><th>Period</th><th style={right}>Fee</th><th>Status</th><th /></tr></thead>
            <tbody>{list.map((r) => (
              <tr key={r.id}>
                <td><strong>{r.title}</strong>{r.exclusive && <span className="badge" style={{ marginLeft: 6 }}>Exclusive</span>}</td>
                <td>{r.direction === 'out' ? 'Licensed out' : 'Bought in'}</td>
                <td>{r.party}</td>
                <td>{r.territory}{r.media && <span className="muted"> · {r.media}</span>}</td>
                <td>{formatDate(r.starts_on)} to {r.ends_on ? formatDate(r.ends_on) : 'open-ended'}</td>
                <td style={right}>{money(r.fee)}</td>
                <td><span className={`badge ${STATE[r.state][1]}`}>{STATE[r.state][0]}</span>{num(r.clashes) > 0 && <span className="badge danger" style={{ marginLeft: 6 }}>Overlaps</span>}</td>
                <td style={{ ...right, whiteSpace: 'nowrap' }}>
                  {r.direction === 'out' && num(r.fee) > 0 && (r.invoice_number ? <span className="muted">{r.invoice_number}</span> : <button className="link" disabled={busy} onClick={() => invoice(r)}>Invoice</button>)}{' '}
                  <button className="link" onClick={() => setEditing(r)}>Edit</button>
                </td>
              </tr>
            ))}</tbody>
          </table>
        </div>
      )}
      {editing && <RightForm row={editing} onClose={() => setEditing(null)} onSaved={load} />}
    </div>
  );
}

function RightForm({ row, onClose, onSaved }: { row: any; onClose: () => void; onSaved: () => Promise<any> }) {
  const keys = ['direction', 'title', 'party', 'customer_id', 'media', 'territory', 'starts_on', 'ends_on', 'fee', 'notes'];
  const [form, setForm] = useState<Record<string, any>>({ ...Object.fromEntries(keys.map((k) => [k, row[k] == null ? '' : String(row[k])])), exclusive: !!row.exclusive });
  const customers = useCustomers();
  const { busy, run } = useSubmit();
  const set = (k: string) => (e: any) => setForm({ ...form, [k]: e.target.value });
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('projects', 'media_right_save', { p_id: row.id || null, p_data: form });
        toast.success('Licence saved');
        await onSaved();
        onClose();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title={row.id ? 'Edit licence' : 'New licence'} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <div className="form-grid">
          <Field label="Type"><select value={form.direction} onChange={set('direction')}><option value="out">Licensed out (we sell)</option><option value="in">Bought in (we pay)</option></select></Field>
          <Field label="Title"><input required maxLength={200} value={form.title} onChange={set('title')} placeholder="Film, book, album or show" /></Field>
        </div>
        <div className="form-grid">
          <Field label="Other party"><input required maxLength={200} value={form.party} onChange={set('party')} placeholder="Broadcaster, publisher, studio" /></Field>
          {form.direction === 'out' && (
            <Field label="Customer to invoice">
              <select value={form.customer_id} onChange={set('customer_id')}>
                <option value="">{customers ? 'Choose later' : 'Loading customers…'}</option>
                {(customers || []).map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
              </select>
            </Field>
          )}
        </div>
        <div className="form-grid">
          <Field label="Territory"><input maxLength={120} value={form.territory} onChange={set('territory')} placeholder="UK, MENA, Worldwide" /></Field>
          <Field label="Media"><input maxLength={120} value={form.media} onChange={set('media')} placeholder="TV, streaming, print, audio" /></Field>
        </div>
        <div className="form-grid">
          <Field label="Starts"><input type="date" required value={form.starts_on} onChange={set('starts_on')} /></Field>
          <Field label="Ends"><input type="date" value={form.ends_on} onChange={set('ends_on')} /></Field>
        </div>
        <div className="form-grid">
          <Field label="Fee"><input type="number" min="0" step="0.01" value={form.fee} onChange={set('fee')} /></Field>
          <label style={{ flexDirection: 'row', alignItems: 'center', gap: 8, display: 'flex' }}><input type="checkbox" checked={form.exclusive} onChange={(e) => setForm({ ...form, exclusive: e.target.checked })} /> Exclusive</label>
        </div>
        <Field label="Notes"><textarea rows={2} maxLength={2000} value={form.notes} onChange={set('notes')} /></Field>
        <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8 }}><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save licence</button></div>
      </form>
    </Modal>
  );
}

// ---------- Royalties ----------

function Royalties() {
  const [data, setData] = useState<any>(null);
  const [editing, setEditing] = useState<any>(null);
  const [statementFor, setStatementFor] = useState<any>(null);
  const [payFor, setPayFor] = useState<any>(null);
  const [importing, setImporting] = useState(false);
  const [settings, setSettings] = useState(false);
  const load = () => rpc('projects', 'media_royalties').then(setData).catch((err) => { toast.error(err.message); setData({ contracts: [], statements: [], sales: [] }); });
  useEffect(() => { load(); }, []);
  const owed = (data?.contracts || []).reduce((s: number, c: any) => s + num(c.owed), 0);
  return (
    <div className="stack">
      <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8, flexWrap: 'wrap' }}>
        <button onClick={() => setSettings(true)}>Accounts</button>
        <button onClick={() => setImporting(true)} disabled={!data?.contracts?.length}>Add sales</button>
        <button className="primary" onClick={() => setEditing({ rate_pct: '10', per_unit: '0', advance: '0', active: true })}>New royalty contract</button>
      </div>
      {!data ? <SkeletonTable rows={4} columns={7} /> : data.contracts.length === 0 ? (
        <div className="card"><EmptyState icon="money" title="No royalty contracts yet" line="Add each author or artist with their rate: a percentage of net receipts, an amount per copy, or both, and any advance paid. Then add sales and post a statement." /></div>
      ) : (
        <>
          <div className="stats">
            <div className="card"><span className="muted">Contracts</span><strong>{data.contracts.length}</strong></div>
            <div className="card"><span className="muted">Sales not yet on a statement</span><strong>{money(data.contracts.reduce((s: number, c: any) => s + num(c.unbilled_revenue), 0))}</strong></div>
            <div className="card"><span className="muted">Royalties owed</span><strong>{money(owed)}</strong></div>
          </div>
          <div className="card table-wrap">
            <table>
              <thead><tr><th>Author or artist</th><th>Title</th><th>Rate</th><th style={right}>Advance left</th><th style={right}>New sales</th><th style={right}>Owed</th><th /></tr></thead>
              <tbody>{data.contracts.map((c: any) => (
                <tr key={c.id}>
                  <td><strong>{c.payee}</strong>{!c.active && <span className="badge" style={{ marginLeft: 6 }}>Ended</span>}</td>
                  <td>{c.title}</td>
                  <td>{num(c.rate_pct) > 0 && `${num(c.rate_pct)}% of net`}{num(c.rate_pct) > 0 && num(c.per_unit) > 0 && ' + '}{num(c.per_unit) > 0 && `${money(c.per_unit)} a copy`}</td>
                  <td style={right}>{money(Math.max(num(c.advance) - num(c.recouped_to_date), 0))}</td>
                  <td style={right}>{num(c.unbilled_units)} units · {money(c.unbilled_revenue)}</td>
                  <td style={right}>{money(c.owed)}</td>
                  <td style={{ ...right, whiteSpace: 'nowrap' }}><button className="link" onClick={() => setStatementFor(c)}>Statement</button>{' '}<button className="link" onClick={() => setEditing(c)}>Edit</button></td>
                </tr>
              ))}</tbody>
            </table>
          </div>
          {data.statements.length > 0 && (
            <div className="card stack">
              <h2 style={{ margin: 0 }}>Statements</h2>
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Author or artist</th><th>Period</th><th style={right}>Net sales</th><th style={right}>Earned</th><th style={right}>Against advance</th><th style={right}>Payable</th><th>Paid</th></tr></thead>
                  <tbody>{data.statements.map((t: any) => (
                    <tr key={t.id}>
                      <td>{t.payee} <span className="muted">· {t.title}</span></td>
                      <td>{formatDate(t.period_start)} to {formatDate(t.period_end)}</td>
                      <td style={right}>{money(t.net_revenue)}</td>
                      <td style={right}>{money(t.earned)}</td>
                      <td style={right}>{money(t.recouped)}</td>
                      <td style={right}>{money(t.payable)}</td>
                      <td>{t.paid_at ? formatDate(t.paid_at) : num(t.payable) > 0 ? <button className="link" onClick={() => setPayFor(t)}>Record payment</button> : '—'}</td>
                    </tr>
                  ))}</tbody>
                </table>
              </div>
            </div>
          )}
        </>
      )}
      {editing && <ContractForm row={editing} onClose={() => setEditing(null)} onSaved={load} />}
      {importing && <SalesImport contracts={data.contracts} onClose={() => setImporting(false)} onSaved={load} />}
      {statementFor && <StatementModal contract={statementFor} onClose={() => setStatementFor(null)} onSaved={load} />}
      {payFor && <PayModal statement={payFor} accounts={data.cash_accounts || []} onClose={() => setPayFor(null)} onSaved={load} />}
      {settings && <RoyaltySettings data={data} onClose={() => setSettings(false)} onSaved={load} />}
    </div>
  );
}

function ContractForm({ row, onClose, onSaved }: { row: any; onClose: () => void; onSaved: () => Promise<any> }) {
  const keys = ['payee', 'payee_email', 'title', 'rate_pct', 'per_unit', 'advance', 'notes'];
  const [form, setForm] = useState<Record<string, any>>({ ...Object.fromEntries(keys.map((k) => [k, row[k] == null ? '' : String(row[k])])), active: row.active !== false });
  const { busy, run } = useSubmit();
  const set = (k: string) => (e: any) => setForm({ ...form, [k]: e.target.value });
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('projects', 'media_royalty_contract_save', { p_id: row.id || null, p_data: form });
        toast.success('Contract saved');
        await onSaved();
        onClose();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title={row.id ? 'Edit royalty contract' : 'New royalty contract'} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <div className="form-grid">
          <Field label="Author or artist"><input required maxLength={200} value={form.payee} onChange={set('payee')} /></Field>
          <Field label="Email"><input type="email" maxLength={254} value={form.payee_email} onChange={set('payee_email')} /></Field>
        </div>
        <Field label="Title"><input required maxLength={200} value={form.title} onChange={set('title')} placeholder="Must match the title in your sales file" /></Field>
        <div className="form-grid">
          <Field label="Percent of net receipts"><input type="number" min="0" max="100" step="0.001" value={form.rate_pct} onChange={set('rate_pct')} /></Field>
          <Field label="Amount per copy or stream"><input type="number" min="0" step="0.0001" value={form.per_unit} onChange={set('per_unit')} /></Field>
        </div>
        <div className="form-grid">
          <Field label="Advance paid"><input type="number" min="0" step="0.01" value={form.advance} onChange={set('advance')} /></Field>
          <label style={{ display: 'flex', flexDirection: 'row', alignItems: 'center', gap: 8 }}><input type="checkbox" checked={form.active} onChange={(e) => setForm({ ...form, active: e.target.checked })} /> Still earning</label>
        </div>
        <p className="muted small">Royalties are set against the advance first. Nothing is owed until the advance is earned back.</p>
        <Field label="Notes"><textarea rows={2} maxLength={2000} value={form.notes} onChange={set('notes')} /></Field>
        <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8 }}><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save contract</button></div>
      </form>
    </Modal>
  );
}

function SalesImport({ contracts, onClose, onSaved }: { contracts: any[]; onClose: () => void; onSaved: () => Promise<any> }) {
  const [one, setOne] = useState({ contract_id: contracts[0]?.id || '', sale_date: today(), channel: '', units: '', net_revenue: '' });
  const [rows, setRows] = useState<any[]>([]);
  const { busy, run } = useSubmit();
  const readFile = async (file?: File) => {
    if (!file) return;
    const grid = parseCsv(await file.text()).filter((r) => r.some((c) => c.trim()));
    const head = (grid.shift() || []).map((h) => h.trim().toLowerCase().replace(/\s+/g, '_'));
    const col = (names: string[]) => head.findIndex((h) => names.includes(h));
    const ti = col(['title', 'isbn_title', 'product']); const di = col(['date', 'sale_date']); const ui = col(['units', 'quantity', 'copies', 'streams']);
    const ri = col(['net_revenue', 'net', 'revenue', 'receipts', 'amount']); const ci = col(['channel', 'store', 'retailer']);
    if (ti < 0 || di < 0) { toast.error('The file needs a title column and a date column'); return; }
    setRows(grid.map((r) => ({ title: r[ti], sale_date: r[di], units: ui >= 0 ? r[ui] : '0', net_revenue: ri >= 0 ? r[ri] : '0', channel: ci >= 0 ? r[ci] : '' })));
  };
  const send = (payload: any[]) => run(async () => {
    try {
      const res = await rpc<any>('projects', 'media_royalty_sales_add', { p_rows: payload });
      toast.success(`${res.added} sales added`, res.skipped.length ? { detail: `${res.skipped.length} rows skipped, for example row ${res.skipped[0].row}: ${res.skipped[0].reason}` } : undefined);
      await onSaved();
      onClose();
    } catch (err: any) { toast.error(err.message); }
  });
  return (
    <Modal title="Add sales" onClose={onClose}>
      <div className="stack">
        <form className="stack" onSubmit={(e) => { e.preventDefault(); send([one]); }}>
          <div className="form-grid">
            <Field label="Contract"><select value={one.contract_id} onChange={(e) => setOne({ ...one, contract_id: e.target.value })}>{contracts.map((c) => <option key={c.id} value={c.id}>{c.payee} · {c.title}</option>)}</select></Field>
            <Field label="Date"><input type="date" required value={one.sale_date} onChange={(e) => setOne({ ...one, sale_date: e.target.value })} /></Field>
          </div>
          <div className="form-grid">
            <Field label="Units"><input type="number" step="1" value={one.units} onChange={(e) => setOne({ ...one, units: e.target.value })} /></Field>
            <Field label="Net receipts"><input type="number" step="0.01" value={one.net_revenue} onChange={(e) => setOne({ ...one, net_revenue: e.target.value })} /></Field>
          </div>
          <Field label="Channel"><input maxLength={80} value={one.channel} onChange={(e) => setOne({ ...one, channel: e.target.value })} placeholder="Bookshop, Amazon, Spotify" /></Field>
          <div style={{ display: 'flex', justifyContent: 'flex-end' }}><button className="primary" disabled={busy}>Add this sale</button></div>
        </form>
        <hr />
        <Field label="Or import a sales report (CSV with title, date, units, net revenue, channel)"><input type="file" accept=".csv,text/csv" onChange={(e) => readFile(e.target.files?.[0])} /></Field>
        {rows.length > 0 && <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}><span className="muted">{rows.length} rows read</span><button className="primary" disabled={busy} onClick={() => send(rows)}>Import {rows.length} rows</button></div>}
      </div>
    </Modal>
  );
}

function StatementModal({ contract, onClose, onSaved }: { contract: any; onClose: () => void; onSaved: () => Promise<any> }) {
  const [through, setThrough] = useState(today());
  const [preview, setPreview] = useState<any>(null);
  const { busy, run } = useSubmit();
  useEffect(() => { rpc('projects', 'media_royalty_preview', { p_contract: contract.id, p_through: through }).then(setPreview).catch((err) => toast.error(err.message)); }, [through]);
  const post = () => run(async () => {
    if (!window.confirm(`Post ${money(preview.payable)} owed to ${contract.payee}? This writes a journal entry to your books.`)) return;
    try { await rpc('projects', 'media_royalty_post', { p_contract: contract.id, p_through: through }); toast.success('Statement posted'); await onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
  });
  return (
    <Modal title={`Royalty statement · ${contract.payee}`} onClose={onClose}>
      <div className="stack">
        <Field label="Sales up to"><input type="date" value={through} onChange={(e) => setThrough(e.target.value)} /></Field>
        {!preview ? <SkeletonTable rows={3} columns={2} /> : (
          <table>
            <tbody>
              <tr><td>Units</td><td style={right}>{num(preview.units)}</td></tr>
              <tr><td>Net receipts</td><td style={right}>{money(preview.net_revenue)}</td></tr>
              <tr><td>Earned at {num(preview.rate_pct)}%{num(preview.per_unit) > 0 && ` + ${money(preview.per_unit)} a unit`}</td><td style={right}>{money(preview.earned)}</td></tr>
              <tr><td>Set against the advance ({money(preview.advance_left)} left)</td><td style={right}>−{money(preview.recouped)}</td></tr>
              <tr><td><strong>Payable now</strong></td><td style={right}><strong>{money(preview.payable)}</strong></td></tr>
            </tbody>
          </table>
        )}
        <p className="muted small">Posting records the royalty as a cost and as money owed to the author. Only owners and admins can post.</p>
        <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8 }}><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy || !preview || (num(preview.units) === 0 && num(preview.net_revenue) === 0)} onClick={post}>Post statement</button></div>
      </div>
    </Modal>
  );
}

function PayModal({ statement, accounts, onClose, onSaved }: { statement: any; accounts: any[]; onClose: () => void; onSaved: () => Promise<any> }) {
  const [account, setAccount] = useState(accounts[0]?.id || '');
  const [date, setDate] = useState(today());
  const { busy, run } = useSubmit();
  const pay = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      if (!window.confirm(`Record ${money(statement.payable)} paid to ${statement.payee}?`)) return;
      try { await rpc('projects', 'media_royalty_pay', { p_statement: statement.id, p_account: account, p_date: date }); toast.success('Payment recorded'); await onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title={`Pay ${statement.payee}`} onClose={onClose}>
      <form className="stack" onSubmit={pay}>
        <p>{money(statement.payable)} for {statement.title}, {formatDate(statement.period_start)} to {formatDate(statement.period_end)}.</p>
        <div className="form-grid">
          <Field label="Paid from"><select required value={account} onChange={(e) => setAccount(e.target.value)}>{accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}</select></Field>
          <Field label="Date"><input type="date" required value={date} onChange={(e) => setDate(e.target.value)} /></Field>
        </div>
        <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8 }}><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy || !account}>Record payment</button></div>
      </form>
    </Modal>
  );
}

function RoyaltySettings({ data, onClose, onSaved }: { data: any; onClose: () => void; onSaved: () => Promise<any> }) {
  const [expense, setExpense] = useState(data.settings?.royalty_expense_account || '');
  const [payable, setPayable] = useState(data.settings?.royalty_payable_account || '');
  const { busy, run } = useSubmit();
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('projects', 'media_royalty_settings_save', { p_expense: expense, p_payable: payable }); toast.success('Accounts saved'); await onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
    });
  };
  const of = (type: string) => (data.accounts || []).filter((a: any) => a.type === type);
  return (
    <Modal title="Royalty accounts" onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <Field label="Royalty cost goes to"><select required value={expense} onChange={(e) => setExpense(e.target.value)}><option value="">Choose an expense account</option>{of('expense').map((a: any) => <option key={a.id} value={a.id}>{a.name}</option>)}</select></Field>
        <Field label="Royalties owed are held in"><select required value={payable} onChange={(e) => setPayable(e.target.value)}><option value="">Choose a liability account</option>{of('liability').map((a: any) => <option key={a.id} value={a.id}>{a.name}</option>)}</select></Field>
        <p className="muted small">Only owners and admins can change these.</p>
        <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8 }}><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
      </form>
    </Modal>
  );
}

// ---------- Ad bookings ----------

function Ads() {
  const [data, setData] = useState<any>(null);
  const [slot, setSlot] = useState<any>(null);
  const [booking, setBooking] = useState(false);
  const load = () => rpc('projects', 'media_ads').then(setData).catch((err) => { toast.error(err.message); setData({ slots: [], orders: [] }); });
  useEffect(() => { load(); }, []);
  const { busy, run } = useSubmit();
  const act = (o: any, fn: string, ask: string, done: string) => run(async () => {
    if (!window.confirm(ask)) return;
    try { await rpc('projects', fn, { p_io: o.id }); toast.success(done); await load(); } catch (err: any) { toast.error(err.message); }
  });
  const STATUS: Record<string, string> = { booked: 'Booked', invoiced: 'Invoiced', cancelled: 'Cancelled' };
  return (
    <div className="stack">
      <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8 }}>
        <button onClick={() => setSlot({ unit: 'spot', capacity_per_day: '1', active: true })}>New ad slot</button>
        <button className="primary" disabled={!data?.slots?.some((s: any) => s.active)} onClick={() => setBooking(true)}>New insertion order</button>
      </div>
      {!data ? <SkeletonTable rows={4} columns={5} /> : (
        <>
          <div className="card stack">
            <h2 style={{ margin: 0 }}>Ad inventory</h2>
            {data.slots.length === 0 ? <EmptyState compact icon="social" title="No ad slots yet" line="Add what you sell: a 30-second prime-time spot, a half page in the Sunday edition, a homepage banner. Set the rate and how many you can run each day." /> : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Slot</th><th>Channel or edition</th><th style={right}>Rate</th><th style={right}>Per day</th><th style={right}>Booked next 30 days</th><th /></tr></thead>
                  <tbody>{data.slots.map((s: any) => (
                    <tr key={s.id}><td><strong>{s.name}</strong>{!s.active && <span className="badge" style={{ marginLeft: 6 }}>Not selling</span>}</td><td>{s.channel || '—'}</td><td style={right}>{money(s.rate)} a {s.unit}</td><td style={right}>{s.capacity_per_day}</td>
                      <td style={right}>{num(s.booked_next_30)} of {s.capacity_per_day * 30}</td><td style={right}><button className="link" onClick={() => setSlot(s)}>Edit</button></td></tr>
                  ))}</tbody>
                </table>
              </div>
            )}
          </div>
          <div className="card stack">
            <h2 style={{ margin: 0 }}>Insertion orders</h2>
            {data.orders.length === 0 ? <EmptyState compact icon="docs" title="No bookings yet" line="Book an advertiser into slots on the dates they want. Full days are refused, and one click invoices the order." /> : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Order</th><th>Advertiser</th><th>Runs</th><th style={right}>Total</th><th>Status</th><th /></tr></thead>
                  <tbody>{data.orders.map((o: any) => (
                    <tr key={o.id}>
                      <td><strong>IO-{String(o.number).padStart(4, '0')}</strong>{o.campaign && <span className="muted"> · {o.campaign}</span>}</td>
                      <td>{o.customer_name}</td>
                      <td>{o.lines.map((l: any) => `${l.quantity}× ${l.slot}, ${formatDate(l.run_date)}`).join('; ')}</td>
                      <td style={right}>{money(o.total)}</td>
                      <td><span className={`badge ${o.status === 'invoiced' ? 'success' : ''}`}>{STATUS[o.status]}</span>{o.invoice_number && <span className="muted"> {o.invoice_number}</span>}</td>
                      <td style={{ ...right, whiteSpace: 'nowrap' }}>{o.status === 'booked' && <>
                        <button className="link" disabled={busy} onClick={() => act(o, 'media_io_invoice', `Invoice ${o.customer_name} ${money(o.total)}? The invoice is sent and posted to your books.`, 'Invoice created')}>Invoice</button>{' '}
                        <button className="link" disabled={busy} onClick={() => act(o, 'media_io_cancel', 'Cancel this booking and free the slots?', 'Booking cancelled')}>Cancel</button></>}</td>
                    </tr>
                  ))}</tbody>
                </table>
              </div>
            )}
          </div>
        </>
      )}
      {slot && <SlotForm row={slot} onClose={() => setSlot(null)} onSaved={load} />}
      {booking && <BookingForm slots={data.slots.filter((s: any) => s.active)} onClose={() => setBooking(false)} onSaved={load} />}
    </div>
  );
}

function SlotForm({ row, onClose, onSaved }: { row: any; onClose: () => void; onSaved: () => Promise<any> }) {
  const [form, setForm] = useState<Record<string, any>>({ name: row.name || '', channel: row.channel || '', unit: row.unit || 'spot', rate: row.rate ?? '', capacity_per_day: String(row.capacity_per_day ?? 1), active: row.active !== false });
  const { busy, run } = useSubmit();
  const set = (k: string) => (e: any) => setForm({ ...form, [k]: e.target.value });
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('projects', 'media_slot_save', { p_id: row.id || null, p_data: form }); toast.success('Slot saved'); await onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title={row.id ? 'Edit ad slot' : 'New ad slot'} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <div className="form-grid">
          <Field label="Name"><input required maxLength={120} value={form.name} onChange={set('name')} placeholder="Prime time 30s" /></Field>
          <Field label="Channel or edition"><input maxLength={120} value={form.channel} onChange={set('channel')} /></Field>
        </div>
        <div className="form-grid">
          <Field label="Sold by the"><select value={form.unit} onChange={set('unit')}>{['spot', 'page', 'half page', 'column cm', 'banner day', 'post'].map((u) => <option key={u}>{u}</option>)}</select></Field>
          <Field label="Rate"><input type="number" min="0" step="0.01" required value={form.rate} onChange={set('rate')} /></Field>
        </div>
        <div className="form-grid">
          <Field label="How many per day"><input type="number" min="1" step="1" required value={form.capacity_per_day} onChange={set('capacity_per_day')} /></Field>
          <label style={{ display: 'flex', flexDirection: 'row', alignItems: 'center', gap: 8 }}><input type="checkbox" checked={form.active} onChange={(e) => setForm({ ...form, active: e.target.checked })} /> On sale</label>
        </div>
        <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8 }}><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save slot</button></div>
      </form>
    </Modal>
  );
}

function BookingForm({ slots, onClose, onSaved }: { slots: any[]; onClose: () => void; onSaved: () => Promise<any> }) {
  const customers = useCustomers();
  const [customer, setCustomer] = useState('');
  const [campaign, setCampaign] = useState('');
  const [lines, setLines] = useState<any[]>([{ slot_id: slots[0]?.id, run_date: today(), quantity: '1', rate: '' }]);
  const { busy, run } = useSubmit();
  const setLine = (i: number, k: string, v: string) => setLines(lines.map((l, n) => (n === i ? { ...l, [k]: v } : l)));
  const rateOf = (l: any) => (l.rate === '' ? num(slots.find((s) => s.id === l.slot_id)?.rate) : num(l.rate));
  const total = lines.reduce((s, l) => s + rateOf(l) * num(l.quantity), 0);
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('projects', 'media_io_book', { p_customer: customer, p_campaign: campaign, p_lines: lines }); toast.success('Booking saved'); await onSaved(); onClose(); } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title="New insertion order" onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <div className="form-grid">
          <Field label="Advertiser"><select required value={customer} onChange={(e) => setCustomer(e.target.value)}><option value="">{customers ? 'Choose a customer' : 'Loading customers…'}</option>{(customers || []).map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></Field>
          <Field label="Campaign"><input maxLength={120} value={campaign} onChange={(e) => setCampaign(e.target.value)} /></Field>
        </div>
        {lines.map((l, i) => (
          <div className="form-grid" key={i} style={{ alignItems: 'end' }}>
            <Field label="Slot"><select value={l.slot_id} onChange={(e) => setLine(i, 'slot_id', e.target.value)}>{slots.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></Field>
            <Field label="Date"><input type="date" required value={l.run_date} onChange={(e) => setLine(i, 'run_date', e.target.value)} /></Field>
            <Field label="How many"><input type="number" min="1" step="1" required value={l.quantity} onChange={(e) => setLine(i, 'quantity', e.target.value)} /></Field>
            <Field label="Rate (blank for list)"><input type="number" min="0" step="0.01" value={l.rate} onChange={(e) => setLine(i, 'rate', e.target.value)} /></Field>
            {lines.length > 1 && <button type="button" className="link" onClick={() => setLines(lines.filter((_, n) => n !== i))}>Remove</button>}
          </div>
        ))}
        <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
          <button type="button" className="link" onClick={() => setLines([...lines, { ...lines[lines.length - 1] }])}>Add another run</button>
          <strong>{money(total)}</strong>
        </div>
        <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8 }}><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Book</button></div>
      </form>
    </Modal>
  );
}
