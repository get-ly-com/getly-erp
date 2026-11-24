import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ManufacturingNav from '@/components/ManufacturingNav';
import { Attention, OverviewState } from '@/components/MfgKit';
import Stat from '@/components/ui/Stat';
import { SkeletonStats } from '@/components/Skeleton';
import ms from '@/styles/manufacturing.module.css';
import ErrorNotice from '@/components/ErrorNotice';
import { cash, date, Figures, FormButton, opts, pct, qty, Table, Tabs, useAct, useOverview } from '@/components/ResKit';
import { today } from '@/lib/api';
import { rpc } from '@/lib/db';

// Oil and gas: joint ventures and cash calls, production sharing contracts, well tests and allocation, and AFEs.
// Reserves and regulator returns are on the Reserves and returns page.
export default function OilGas() {
  return <AppShell><OilGasApp /></AppShell>;
}

type Tab = 'jv' | 'afe' | 'psc' | 'wells';
const TABS: [Tab, string][] = [['jv', 'Joint ventures'], ['afe', 'AFEs'], ['psc', 'Production sharing'], ['wells', 'Well tests and allocation']];
const AFE_KINDS: [string, string][] = [['drilling', 'Drilling'], ['completion', 'Completion'], ['workover', 'Workover'], ['facilities', 'Facilities'], ['seismic', 'Seismic'], ['abandonment', 'Abandonment'], ['other', 'Other']];
const COST_CATS: [string, string][] = [['exploration', 'Exploration'], ['development', 'Development'], ['operating', 'Operating'], ['abandonment', 'Abandonment']];

function OilGasApp() {
  const router = useRouter();
  const [tab, setTab] = useState<Tab>('jv');
  const { data, error, reload } = useOverview('mfg', 'og_overview');
  useEffect(() => { const q = router.query.tab; if (typeof q === 'string' && TABS.some(([k]) => k === q)) setTab(q as Tab); }, [router.query.tab]);
  const d = data || {};
  return (
    <div className={`stack ${ms.page}`}>
      <ManufacturingNav />
      <div className="page-head"><div>
        <h1>Oil and gas ventures</h1>
        <p className="muted">Partners and cash calls, spending approvals (AFEs), cost recovery under a production sharing contract, and well-by-well volumes.</p>
      </div></div>
      {error ? <ErrorNotice title="Could not load this page" message={error} onRetry={reload} /> : <OverviewState data={data} reload={reload} />}
      {error ? null : !data ? <SkeletonStats count={3} /> : Object.keys(d).length > 0 && (() => {
        const afes = d.afes || [];
        const over = afes.filter((a: any) => a.over_budget);
        const drafts = afes.filter((a: any) => a.status === 'draft');
        const calls = (d.jvs || []).flatMap((j: any) => (j.calls || []).map((c: any) => ({ ...c, jv: j.name })));
        const dueCalls = calls.filter((c: any) => c.due_date && String(c.due_date).slice(0, 10) < today() && !c.paid);
        const approvedBudget = afes.filter((a: any) => a.status === 'approved').reduce((sum: number, a: any) => sum + Number(a.total_budget || 0), 0);
        const approvedSpent = afes.filter((a: any) => a.status === 'approved').reduce((sum: number, a: any) => sum + Number(a.spent || 0), 0);
        return (
          <>
            <div className={ms.tiles}>
              <Stat label="AFEs over budget" value={over.length} tone={over.length ? 'bad' : afes.length ? 'good' : undefined}
                note={over.length ? 'Ask partners for a supplement' : 'Every AFE is within budget'} />
              <Stat label="Spent on approved AFEs" value={cash(approvedSpent)} note={`of ${cash(approvedBudget)} approved`} />
              <Stat label="Joint ventures" value={(d.jvs || []).length} note={`${calls.length} cash ${calls.length === 1 ? 'call' : 'calls'} raised`} />
            </div>
            <Attention tone={over.length ? 'danger' : 'warn'} items={[
              ...over.map((a: any) => ({ key: `o-${a.id}`, tag: 'Over budget', text: <>{a.number} {a.title} · {pct(a.used_pct)} of budget used</>, onClick: () => setTab('afe'), action: 'Open AFEs' })),
              ...drafts.map((a: any) => ({ key: `d-${a.id}`, tag: 'Waiting for approval', text: <>{a.number} {a.title} · {cash(a.total_budget)}</>, onClick: () => setTab('afe'), action: 'Review' })),
              ...dueCalls.map((c: any) => ({ key: `c-${c.id}`, tag: 'Cash call past due date', text: <>{c.jv} · {c.description} · {cash(c.total)}, due {date(c.due_date)}</>, onClick: () => setTab('jv'), action: 'Open venture' }))
            ]} />
          </>
        );
      })()}
      {!error && <>
      <Tabs panelId="oil-gas-panel" tabs={TABS} tab={tab} setTab={setTab} label="Oil and gas" />
      <div role="tabpanel" id="oil-gas-panel" aria-labelledby={`oil-gas-panel-tab-${tab}`}>
        {tab === 'jv' && <Ventures d={d} reload={reload} />}
        {tab === 'afe' && <Afes d={d} reload={reload} />}
        {tab === 'psc' && <Psc d={d} reload={reload} />}
        {tab === 'wells' && <Wells d={d} reload={reload} />}
      </div>
      </>}
    </div>
  );
}

type P = { d: any; reload: () => Promise<any> };

function Ventures({ d, reload }: P) {
  const { busy, act } = useAct(reload);
  const [statement, setStatement] = useState<any>(null);
  return (
    <div className="stack">
      <div className="card" style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
        <span className="muted">Each partner's share of costs follows its working interest. Cash calls are invoiced to partners and held as advances, not sales.</span>
        <FormButton primary label="Add joint venture" fields={[{ key: 'name', label: 'Name', required: true }, { key: 'site_id', label: 'Field or well', type: 'select', options: opts(d.sites) },
          { key: 'we_operate', label: 'We are the operator', type: 'checkbox' }] as any} initial={{ we_operate: true }}
          onSubmit={(f) => act(() => rpc('mfg', 'og_jv_save', { p_data: f }), 'Saved')} />
      </div>
      {(d.jvs || []).map((j: any) => {
        const total = (j.partners || []).reduce((s: number, p: any) => s + Number(p.interest_pct), 0);
        return (
          <div key={j.id} className="stack">
            <Table title={`${j.name}${j.we_operate ? ' (we operate)' : ''}`} rows={j.partners} empty="Add the partners and their working interests."
              actions={<>
                <FormButton label="Add partner" fields={[{ key: 'name', label: 'Partner', required: true }, { key: 'is_us', label: 'This is our company', type: 'checkbox' },
                  { key: 'customer_id', label: 'Invoice them as customer', type: 'select', options: opts(d.customers) }, { key: 'interest_pct', label: 'Working interest (%)', type: 'number', required: true }] as any}
                  onSubmit={(f) => act(() => rpc('mfg', 'og_jv_partner_save', { p_jv: j.id, p_data: f }), 'Saved')} />
                <FormButton label="Add shared cost" fields={[{ key: 'cost_date', label: 'Date', type: 'date', required: true }, { key: 'category', label: 'Type', type: 'select', options: [...COST_CATS, ['overhead', 'Overhead']], required: true },
                  { key: 'description', label: 'What for', required: true }, { key: 'amount', label: 'Gross amount (100%)', type: 'number', required: true }] as any} initial={{ cost_date: today() }}
                  onSubmit={(f) => act(() => rpc('mfg', 'og_jv_cost_add', { p_jv: j.id, p_data: f }), 'Saved')} />
                {j.we_operate && <FormButton primary label="Issue cash call" disabled={Math.abs(total - 100) > 0.0001} fields={[{ key: 'description', label: 'What it is for', required: true },
                  { key: 'total', label: 'Total called (100%)', type: 'number', required: true }, { key: 'due', label: 'Due', type: 'date', required: true }] as any}
                  onSubmit={(f) => act(() => rpc('mfg', 'og_cash_call_issue', { p_jv: j.id, p_total: Number(f.total), p_due: f.due, p_description: f.description }), (r) => `${r.invoices} partner invoices sent`)} />}
                <button disabled={busy} aria-busy={busy || undefined} onClick={() => act(async () => setStatement(await rpc('mfg', 'og_jv_statement', { p_jv: j.id })))}>Partner statement</button>
              </>}
              cols={[['Partner', (p) => <>{p.name}{p.is_us && <span className="badge"> Us</span>}</>], ['Customer', (p) => p.customer || '—', undefined, true], ['Working interest', (p) => pct(p.interest_pct), 'right']]}>
              {Math.abs(total - 100) > 0.0001 && <p className="muted">Working interests add up to {qty(total, 4)}%. They must total 100% before a cash call.</p>}
            </Table>
            <Table search="Search cash calls" title="Cash calls" rows={j.calls} empty="No cash calls yet." cols={[['Date', (c) => date(c.call_date)], ['For', (c) => c.description], ['Due', (c) => date(c.due_date), undefined, true], ['Total', (c) => cash(c.total), 'right']]} />
            <Table search="Search costs" title="Shared costs" rows={j.costs} empty="No costs yet." cols={[['Date', (c) => date(c.cost_date)], ['Type', (c) => c.category, undefined, true], ['For', (c) => c.description], ['Gross', (c) => cash(c.amount), 'right']]} />
          </div>
        );
      })}
      {statement && <div className="card stack"><h3 style={{ margin: 0 }}>Partner statement: {statement.jv} to {date(statement.to)}</h3>
        <p className="muted">Balance is cash called less share of costs. Positive means the partner has paid in more than its share so far.</p>
        <Figures data={statement} name="jv-statement" /></div>}
    </div>
  );
}

function Afes({ d, reload }: P) {
  const { busy, act } = useAct(reload);
  const fields = [{ key: 'number', label: 'AFE number', required: true }, { key: 'title', label: 'What it is for', required: true },
    { key: 'kind', label: 'Type', type: 'select', options: AFE_KINDS, required: true }, { key: 'site_id', label: 'Well or field', type: 'select', options: opts(d.sites) },
    { key: 'jv_id', label: 'Joint venture (costs are shared with partners)', type: 'select', options: opts(d.jvs) }, { key: 'budget', label: 'Budget', type: 'number', required: true },
    { key: 'notes', label: 'Notes', type: 'textarea' }] as any;
  return (
    <Table search="Search AFEs" title="Authorities for expenditure" rows={d.afes} empty="No AFEs yet."
      actions={<FormButton primary label="New AFE" fields={fields} initial={{ kind: 'drilling' }} onSubmit={(f) => act(() => rpc('mfg', 'og_afe_save', { p_data: f }), 'Saved as draft')} />}
      cols={[
        ['AFE', (a) => <><strong>{a.number}</strong> {a.title}<div className="muted">{a.kind}{a.site ? ` · ${a.site}` : ''}</div></>],
        ['Status', (a) => <span className={`badge ${a.status === 'approved' ? 'success' : ''}`}>{a.status}</span>],
        ['Budget', (a) => <>{cash(a.total_budget)}{Number(a.supplements) > 0 && <div className="muted">incl. {cash(a.supplements)} added</div>}</>, 'right', true],
        ['Spent', (a) => cash(a.spent), 'right'],
        ['Used', (a) => <span className={a.over_budget ? ms.bad : undefined}>{pct(a.used_pct)}{a.over_budget ? ' over' : ''}</span>, 'right', true],
        ['', (a) => <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end', flexWrap: 'wrap' }}>
          {a.status === 'draft' && <><FormButton small label="Edit" fields={fields} initial={a} onSubmit={(f) => act(() => rpc('mfg', 'og_afe_save', { p_id: a.id, p_data: f }), 'Saved')} />
            <button className="link" disabled={busy} aria-busy={busy || undefined} onClick={() => act(() => rpc('mfg', 'og_afe_status', { p_afe: a.id, p_status: 'approved' }), 'Approved')}>Approve</button></>}
          {a.status === 'approved' && <>
            <FormButton small label="Book cost" fields={[{ key: 'cost_date', label: 'Date', type: 'date', required: true }, { key: 'description', label: 'What for', required: true },
              { key: 'vendor', label: 'Supplier' }, { key: 'reference', label: 'Invoice or reference' }, { key: 'amount', label: 'Amount', type: 'number', required: true }] as any} initial={{ cost_date: today() }}
              onSubmit={(f) => act(() => rpc('mfg', 'og_afe_cost_add', { p_afe: a.id, p_data: f }), (r) => r.over_budget ? `Booked. This AFE is now ${qty(r.used_pct, 1)}% spent, over budget.` : 'Booked')} />
            <FormButton small label="Add budget" fields={[{ key: 'amount', label: 'Extra amount', type: 'number', required: true }, { key: 'reason', label: 'Why', required: true }] as any}
              onSubmit={(f) => act(() => rpc('mfg', 'og_afe_supplement', { p_afe: a.id, p_amount: Number(f.amount), p_reason: f.reason }), 'Supplement added')} />
            <button className="link" disabled={busy} aria-busy={busy || undefined} onClick={() => act(() => rpc('mfg', 'og_afe_status', { p_afe: a.id, p_status: 'closed' }), 'Closed')}>Close</button></>}
          {a.status === 'closed' && <button className="link" disabled={busy} aria-busy={busy || undefined} onClick={() => act(() => rpc('mfg', 'og_afe_status', { p_afe: a.id, p_status: 'approved' }), 'Reopened')}>Reopen</button>}
        </div>, 'right'],
      ]} />
  );
}

function Psc({ d, reload }: P) {
  const { busy, act } = useAct(reload);
  const [range, setRange] = useState({ from: today().slice(0, 8) + '01', to: today() });
  const [preview, setPreview] = useState<any>(null);
  return (
    <div className="stack">
      <div className="card" style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
        <span className="muted">Revenue comes from the production value logged at the contract's field. Unrecovered costs carry forward to the next period.</span>
        <FormButton primary label="Add contract" fields={[{ key: 'name', label: 'Contract', required: true }, { key: 'site_id', label: 'Field or well', type: 'select', options: opts(d.sites), required: true },
          { key: 'royalty_pct', label: 'Royalty (%)', type: 'number' }, { key: 'cost_cap_pct', label: 'Cost recovery limit (% of revenue after royalty)', type: 'number', required: true },
          { key: 'contractor_pct', label: 'Our share of profit oil (%)', type: 'number', required: true },
          { key: 'steps', label: 'R-factor steps (optional), for example 0:60, 1:50, 1.5:40', help: 'R-factor from : our share %. Overrides the share above.' }] as any}
          onSubmit={(f) => act(() => rpc('mfg', 'og_psc_save', { p_data: { ...f, r_steps: String(f.steps || '').split(',').filter((x) => x.includes(':')).map((x) => { const [r, s] = x.split(':'); return { r_from: r.trim(), contractor_pct: s.trim() }; }) } }), 'Saved')} />
      </div>
      <div className="card" style={{ display: 'flex', gap: 8, alignItems: 'end', flexWrap: 'wrap' }}>
        <label>Period from<input type="date" value={range.from} onChange={(e) => setRange({ ...range, from: e.target.value })} /></label>
        <label>To<input type="date" value={range.to} onChange={(e) => setRange({ ...range, to: e.target.value })} /></label>
      </div>
      {(d.pscs || []).map((c: any) => (
        <div key={c.id} className="stack">
          <Table title={`${c.name} · ${c.site}`} rows={c.periods} empty="No periods worked out yet."
            actions={<>
              <FormButton label="Add cost" fields={[{ key: 'cost_date', label: 'Date', type: 'date', required: true }, { key: 'category', label: 'Type', type: 'select', options: COST_CATS, required: true },
                { key: 'description', label: 'What for', required: true }, { key: 'amount', label: 'Amount', type: 'number', required: true }, { key: 'recoverable', label: 'Can be recovered under the contract', type: 'checkbox' }] as any}
                initial={{ cost_date: today(), recoverable: true }} onSubmit={(f) => act(() => rpc('mfg', 'og_psc_cost_add', { p_psc: c.id, p_data: f }), 'Saved')} />
              <button disabled={busy} aria-busy={busy || undefined} onClick={() => act(async () => setPreview({ name: c.name, ...(await rpc('mfg', 'og_psc_run', { p_psc: c.id, p_from: range.from, p_to: range.to, p_save: false })) }))}>Work out period</button>
              <button className="primary" disabled={busy} aria-busy={busy || undefined} onClick={() => act(() => rpc('mfg', 'og_psc_run', { p_psc: c.id, p_from: range.from, p_to: range.to, p_save: true }), 'Period saved', 'Save this period? Later periods carry its unrecovered cost forward.').then(() => setPreview(null))}>Save period</button>
              {(c.periods || []).length > 0 && <button className="link" disabled={busy} aria-busy={busy || undefined} onClick={() => act(() => rpc('mfg', 'og_psc_undo_last', { p_psc: c.id }), 'Last period removed', 'Remove the last saved period?')}>Undo last</button>}
            </>}
            cols={[['Period', (p) => `${date(p.period_from)} to ${date(p.period_to)}`], ['Revenue', (p) => cash(p.gross_revenue), 'right', true], ['Royalty', (p) => cash(p.royalty), 'right', true],
              ['Cost oil', (p) => cash(p.cost_oil), 'right', true], ['Carried forward', (p) => cash(p.carry_forward), 'right', true], ['Profit oil', (p) => cash(p.profit_oil), 'right', true],
              ['R-factor', (p) => qty(p.r_factor, 2), 'right', true], ['Our share', (p) => pct(p.contractor_pct), 'right', true], ['Our take', (p) => cash(p.contractor_take), 'right'], ['Government take', (p) => cash(p.government_take), 'right']]} />
        </div>
      ))}
      {preview && <div className="card stack"><h3 style={{ margin: 0 }}>{preview.name}: {date(preview.period_from)} to {date(preview.period_to)} (not saved)</h3><Figures data={preview} name="psc-period" /></div>}
    </div>
  );
}

function Wells({ d, reload }: P) {
  const { busy, act } = useAct(reload);
  const wells = (d.sites || []).filter((s: any) => s.kind === 'well');
  const [alloc, setAlloc] = useState<any>({ facility: '', period_from: today().slice(0, 8) + '01', period_to: today(), oil_bbl: '', gas_mcf: '', water_bbl: '', days: {} as Record<string, string> });
  const run = () => act(() => rpc('mfg', 'og_allocate', { p_data: { ...alloc, wells: Object.entries(alloc.days).filter(([, v]) => v !== '').map(([site_id, days_on]) => ({ site_id, days_on })) } }),
    (r) => `Shared out. Oil factor ${qty(r.oil_factor, 4)}`);
  return (
    <div className="stack">
      <Table search="Search well tests" title="Well tests" rows={d.tests} empty="No tests yet. Add your wells under Sites and production with type Well."
        actions={<FormButton primary label="Record well test" fields={[{ key: 'site_id', label: 'Well', type: 'select', options: opts(wells), required: true },
          { key: 'tested_on', label: 'Date', type: 'date', required: true }, { key: 'hours', label: 'Test length (hours)', type: 'number', required: true },
          { key: 'oil_bbl', label: 'Oil (bbl)', type: 'number' }, { key: 'gas_mcf', label: 'Gas (mcf)', type: 'number' }, { key: 'water_bbl', label: 'Water (bbl)', type: 'number' }, { key: 'choke', label: 'Choke' }] as any}
          initial={{ tested_on: today(), hours: 24 }} onSubmit={(f) => act(() => rpc('mfg', 'og_well_test_save', { p_data: f }), 'Saved')} />}
        cols={[['Well', (t) => t.well], ['Date', (t) => date(t.tested_on)], ['Hours', (t) => qty(t.hours), 'right', true], ['Oil / day', (t) => qty(t.oil_per_day), 'right'],
          ['Gas / day', (t) => qty(t.gas_per_day), 'right', true], ['Water / day', (t) => qty(t.water_per_day), 'right', true], ['Water cut', (t) => pct(t.water_cut_pct), 'right', true]]} />
      <div className="card stack">
        <h3 style={{ margin: 0 }}>Share fiscal meter volumes back to wells</h3>
        <p className="muted">Each well's expected volume is its latest test rate times its days on. The measured total is shared in proportion.</p>
        <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(160px, 1fr))', gap: 8 }}>
          <label>Facility or meter<input value={alloc.facility} onChange={(e) => setAlloc({ ...alloc, facility: e.target.value })} /></label>
          <label>From<input type="date" value={alloc.period_from} onChange={(e) => setAlloc({ ...alloc, period_from: e.target.value })} /></label>
          <label>To<input type="date" value={alloc.period_to} onChange={(e) => setAlloc({ ...alloc, period_to: e.target.value })} /></label>
          <label>Oil measured (bbl)<input type="number" value={alloc.oil_bbl} onChange={(e) => setAlloc({ ...alloc, oil_bbl: e.target.value })} /></label>
          <label>Gas measured (mcf)<input type="number" value={alloc.gas_mcf} onChange={(e) => setAlloc({ ...alloc, gas_mcf: e.target.value })} /></label>
          <label>Water measured (bbl)<input type="number" value={alloc.water_bbl} onChange={(e) => setAlloc({ ...alloc, water_bbl: e.target.value })} /></label>
        </div>
        <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(160px, 1fr))', gap: 8 }}>
          {wells.map((w: any) => <label key={w.id}>{w.name}: days on<input type="number" placeholder="not flowing" value={alloc.days[w.id] ?? ''} onChange={(e) => setAlloc({ ...alloc, days: { ...alloc.days, [w.id]: e.target.value } })} /></label>)}
        </div>
        <div><button className="primary" disabled={busy} aria-busy={busy || undefined} onClick={run}>Share out</button></div>
      </div>
      {(d.allocations || []).map((a: any) => (
        <Table key={a.id} title={`${a.facility}: ${date(a.period_from)} to ${date(a.period_to)}`} rows={a.lines}
          actions={a.posted ? <span className="badge success">In production</span> : <>
            <button className="primary" disabled={busy} aria-busy={busy || undefined} onClick={() => act(() => rpc('mfg', 'og_allocation_post', { p_allocation: a.id }), (n) => `${n} wells added to production`)}>Add to production</button>
            <button className="link" disabled={busy} aria-busy={busy || undefined} onClick={() => act(() => rpc('mfg', 'og_allocation_remove', { p_allocation: a.id }), 'Removed', 'Remove this allocation?')}>Remove</button></>}
          cols={[['Well', (l) => l.well], ['Days on', (l) => qty(l.days_on), 'right', true], ['Expected oil', (l) => qty(l.theo_oil), 'right', true], ['Oil (bbl)', (l) => qty(l.oil_bbl), 'right'],
            ['Gas (mcf)', (l) => qty(l.gas_mcf), 'right'], ['Water (bbl)', (l) => qty(l.water_bbl), 'right', true]]}>
          <p className="muted">Factors: oil {qty(a.oil_factor, 4)}, gas {qty(a.gas_factor, 4)}, water {qty(a.water_factor, 4)}</p>
        </Table>
      ))}
    </div>
  );
}
