import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import shopCss from '@/styles/shop.module.css';
import Stat from '@/components/ui/Stat';
import ShopNav, { Attention, amount } from '@/components/ShopNav';
import { toast } from '@/components/Toast';
import { LoadState, MethodSelect, Tabs } from '@/components/SectorKit';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';
import { SortTh, useSort } from '@/components/AccountingKit';
import { formatDate } from '@/lib/api';
import { count } from '@/lib/format';

export default function ShopCarWash() {
  return <AppShell><CarWashApp /></AppShell>;
}

type View = 'queue' | 'cards' | 'setup';
const COLUMNS: [string, string][] = [['waiting', 'Waiting'], ['washing', 'Washing'], ['ready', 'Ready for pickup']];

function CarWashApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [view, setView] = useState<View>('queue');
  const load = useCallback(async () => {
    try { setData(await rpc('commerce', 'cw_overview')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); const id = setInterval(load, 20000); return () => clearInterval(id); }, [load]);
  return (
    <div className="stack">
      <ShopNav />
      <div className="page-head"><div><h1>Car wash</h1><p className="muted">Add each car to the queue, move it through the bays, then take payment or use the customer&rsquo;s punch card or membership. Payments go to the same accounts as the register.</p></div></div>
      <LoadState error={error} data={data} reload={load} what="Car wash">
        {data && <>
          <Attention clear="No car is waiting to be picked up." items={[
            data.queue.filter((q: any) => q.status === 'ready').length > 0 && { label: `${data.queue.filter((q: any) => q.status === 'ready').length} ready for pickup, take payment`, onClick: () => setView('queue'), cta: 'Queue', tone: 'warn' },
            data.queue.filter((q: any) => q.status === 'waiting').length > 3 && { label: `${data.queue.filter((q: any) => q.status === 'waiting').length} cars waiting for a bay`, onClick: () => setView('queue'), cta: 'Queue', tone: 'danger' },
            data.packages.length === 0 && { label: 'No wash packages yet, so cars can’t be added', onClick: () => setView('setup'), cta: 'Add one', tone: 'danger' }
          ]} />
          <div className="stats">
            <Stat label="In the queue" value={count(data.queue.filter((q: any) => q.status !== 'paid').length)} />
            <Stat label="Cars done today" value={count(data.today_cars)} />
            <Stat label="Taken today" value={amount(data.today_takings, data.currency)} note="Not counting cards and memberships" />
          </div>
          <Tabs panelId="car-wash-panel" label="Car wash" value={view} onChange={setView} tabs={[['queue', 'Queue board'], ['cards', 'Cards and memberships'], ['setup', 'Packages and plans']]} />
          <div role="tabpanel" id="car-wash-panel" aria-labelledby={`car-wash-panel-tab-${view}`}>
            {view === 'queue' && <Queue data={data} onDone={load} />}
            {view === 'cards' && <Cards data={data} onDone={load} />}
            {view === 'setup' && <Setup data={data} onDone={load} />}
          </div>
        </>}
      </LoadState>
    </div>
  );
}

function Queue({ data, onDone }: { data: any; onDone: () => void }) {
  const [f, setF] = useState({ plate: '', pkg: data.packages[0]?.id || '', name: '', phone: '', sms: false });
  const [settle, setSettle] = useState<any>(null);
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const add = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { const q = await rpc('commerce', 'cw_add', { p_plate: f.plate, p_package: f.pkg, p_name: f.name || null, p_phone: f.phone || null, p_sms_ok: f.sms }); toast.success(`Car #${q.number} added`); setF({ ...f, plate: '', name: '', phone: '', sms: false }); setProblem(''); onDone(); } catch (err: any) { setProblem(err.message); }
    });
  };
  const move = (id: string, status: string) => run(async () => {
    let bay: string | null = null;
    if (status === 'washing') bay = window.prompt('Which bay?', 'Bay 1');
    if (status === 'cancelled' && !(await confirmDialog('Take this car off the queue?'))) return;
    try { await rpc('commerce', 'cw_move', { p_id: id, p_status: status, p_bay: bay }); onDone(); } catch (err: any) { toast.error(err.message); }
  });
  if (data.packages.length === 0) return <section className="card"><EmptyState compact icon="inbox" title="Add your wash packages first" line="Open Packages and plans." /></section>;
  return (
    <div className="stack">
      <section className="card">
        <form onSubmit={add} className="form-grid">
          <label>Vehicle number<input required value={f.plate} onChange={(e) => setF({ ...f, plate: e.target.value })} /></label>
          <label>Package<select value={f.pkg} onChange={(e) => setF({ ...f, pkg: e.target.value })}>{data.packages.map((p: any) => <option key={p.id} value={p.id}>{p.name} · {amount(p.price, data.currency)}</option>)}</select></label>
          <label>Customer<input value={f.name} onChange={(e) => setF({ ...f, name: e.target.value })} placeholder="Optional" /></label>
          <label>Phone<input value={f.phone} onChange={(e) => setF({ ...f, phone: e.target.value })} /></label>
          <label style={{ flexDirection: 'row', alignItems: 'center', gap: 6 }}><input type="checkbox" checked={f.sms} onChange={(e) => setF({ ...f, sms: e.target.checked })} /> Text me when it&apos;s ready</label>
          <div className="form-actions"><button className="primary" disabled={busy}>Add to queue</button></div>
        </form>
        {problem && <p className="error" role="alert">{problem}</p>}
      </section>
      <div className="stats">
        {COLUMNS.map(([k, label]) => {
          const cars = data.queue.filter((q: any) => q.status === k);
          return (
            <section className="card stack" key={k}>
              <h2>{label} ({count(cars.length)})</h2>
              {cars.length === 0 && <p className="muted small">None</p>}
              {cars.map((q: any) => (
                <div key={q.id} className="card">
                  <strong>#{q.number} · {q.plate}</strong>
                  <div className="muted small">{q.package}{q.bay ? ` · ${q.bay}` : ''}{q.customer_name ? ` · ${q.customer_name}` : ''}</div>
                  <div className="form-actions">
                    {k === 'waiting' && <button type="button" className="small" onClick={() => move(q.id, 'washing')}>Start</button>}
                    {k === 'washing' && <button type="button" className="small" onClick={() => move(q.id, 'ready')}>Done</button>}
                    {k !== 'waiting' && <button type="button" className="small" onClick={() => setSettle(q)}>Take payment</button>}
                    {k === 'waiting' && <button type="button" className="small" onClick={() => move(q.id, 'cancelled')}>Remove</button>}
                  </div>
                </div>
              ))}
            </section>
          );
        })}
      </div>
      {settle && <Settle car={settle} data={data} onClose={() => setSettle(null)} onSaved={() => { setSettle(null); onDone(); }} />}
    </div>
  );
}

function Settle({ car, data, onClose, onSaved }: { car: any; data: any; onClose: () => void; onSaved: () => void }) {
  const match = data.cards.find((c: any) => c.usable && c.plate === car.plate);
  const [how, setHow] = useState(match ? 'card' : 'pay');
  const [method, setMethod] = useState('cash');
  const [code, setCode] = useState(match?.code || '');
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const submit = async (e: FormEvent) => {
    e.preventDefault();
    if (!(await confirmDialog(how === 'card' ? `Use card ${code} for car #${car.number}?` : `Take ${amount(car.price, data.currency)} by ${method}?`))) return;
    run(async () => {
      try {
        const r = await rpc('commerce', 'cw_settle', { p_id: car.id, p_method: how === 'pay' ? method : null, p_card_code: how === 'card' ? code : null, p_confirm: true });
        toast.success('Car settled', { detail: how === 'card' ? (r.washes_left == null ? 'Membership' : `${r.washes_left} washes left`) : r.invoice_number });
        onSaved();
      } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title={`Car #${car.number} · ${car.plate}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p>{car.package} · {amount(car.price, data.currency)}</p>
        <div className="form-grid">
          <label>How<select value={how} onChange={(e) => setHow(e.target.value)}><option value="pay">Pay now</option><option value="card">Punch card or membership</option></select></label>
          {how === 'pay' ? <MethodSelect value={method} onChange={setMethod} /> : <label>Card code<input required value={code} onChange={(e) => setCode(e.target.value)} placeholder="W..." /></label>}
        </div>
        {problem && <p className="error" role="alert">{problem}</p>}
        <div className="form-actions"><button className="primary" disabled={busy}>Settle</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function Cards({ data, onDone }: { data: any; onDone: () => void }) {
  const [f, setF] = useState({ plan: data.plans[0]?.id || '', name: '', phone: '', plate: '', method: 'cash' });
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const plan = data.plans.find((p: any) => p.id === f.plan);
  const [find, setFind] = useState('');
  const shown = useMemo(() => {
    const q = find.trim().toLowerCase();
    return q ? data.cards.filter((c: any) => [c.code, c.customer, c.phone, c.plate].some((v) => String(v || '').toLowerCase().includes(q))) : data.cards;
  }, [data.cards, find]);
  const { sorted, sort, toggle } = useSort<any>(shown, (c, key) => (key === 'left' ? (c.kind === 'unlimited' ? Infinity : Number(c.washes_left)) : key === 'valid' ? c.valid_to : c[key]));
  const submit = async (e: FormEvent) => {
    e.preventDefault();
    if (!(await confirmDialog(`Sell ${plan?.name} to ${f.name} for ${amount(plan?.price, data.currency)}?`))) return;
    run(async () => {
      try { const c = await rpc('commerce', 'cw_sell_card', { p_plan: f.plan, p_name: f.name, p_phone: f.phone || null, p_plate: f.plate || null, p_method: f.method, p_confirm: true }); toast.success(`Card ${c.code} sold`); setF({ ...f, name: '', phone: '', plate: '' }); onDone(); } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <div className="stack">
      <section className="card">
        <h2>Sell a card or membership</h2>
        {data.plans.length === 0 ? <p className="muted">Add a plan under Packages and plans first.</p> : (
          <form onSubmit={submit}>
            <div className="form-grid">
              <label>Plan<select value={f.plan} onChange={(e) => setF({ ...f, plan: e.target.value })}>{data.plans.map((p: any) => <option key={p.id} value={p.id}>{p.name} · {amount(p.price, data.currency)}</option>)}</select></label>
              <label>Customer<input required value={f.name} onChange={(e) => setF({ ...f, name: e.target.value })} /></label>
              <label>Phone<input value={f.phone} onChange={(e) => setF({ ...f, phone: e.target.value })} /></label>
              <label>Vehicle (blank for any)<input value={f.plate} onChange={(e) => setF({ ...f, plate: e.target.value })} /></label>
              <MethodSelect value={f.method} onChange={(v) => setF({ ...f, method: v })} />
            </div>
            {problem && <p className="error" role="alert">{problem}</p>}
            <div className="form-actions"><button className="primary" disabled={busy}>Sell</button></div>
          </form>
        )}
      </section>
      <section className="card stack">
        {data.cards.length === 0 ? <EmptyState compact icon="inbox" title="No cards yet" line="Cards and memberships you sell show up here." /> : <>
          <label>Find a card<input type="search" value={find} onChange={(e) => setFind(e.target.value)} placeholder="Code, customer, phone or vehicle" /></label>
          {sorted.length === 0 ? <EmptyState compact icon="search" title="No card matches" line={`Nothing matches "${find}".`} action={{ label: 'Clear search', onClick: () => setFind('') }} /> : (
            <div className={`table-wrap ${shopCss.hide3} ${shopCss.hide4} ${shopCss.hide6}`}><table>
              <thead><tr><SortTh sortKey="code" sort={sort} onSort={toggle}>Code</SortTh><SortTh sortKey="customer" sort={sort} onSort={toggle}>Customer</SortTh><th>Plan</th><th>Vehicle</th><SortTh sortKey="left" sort={sort} onSort={toggle} numeric>Washes left</SortTh><SortTh sortKey="valid" sort={sort} onSort={toggle}>Valid to</SortTh><th><span className="sr-only">Status</span></th></tr></thead>
              <tbody>{sorted.map((c: any) => <tr key={c.id}><td>{c.code}</td><td>{c.customer}<div className="muted small">{c.phone || ''}</div></td><td>{c.plan}</td><td>{c.plate || 'Any'}</td><td className="num">{c.kind === 'unlimited' ? 'Unlimited' : count(c.washes_left)}</td><td>{formatDate(c.valid_to)}</td><td>{c.usable ? <span className="badge paid">Usable</span> : <span className="badge">Used up</span>}</td></tr>)}</tbody>
            </table></div>
          )}
        </>}
      </section>
    </div>
  );
}

function Setup({ data, onDone }: { data: any; onDone: () => void }) {
  const [pkg, setPkg] = useState({ name: '', price: '', minutes: '20' });
  const [plan, setPlan] = useState({ name: '', kind: 'punch', washes: '5', days: '90', price: '', pkg: '' });
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  if (!data.can_manage) return <section className="card"><EmptyState compact icon="lock" title="Only an owner or admin changes packages" /></section>;
  const addPkg = (e: FormEvent) => { e.preventDefault(); run(async () => { try { await rpc('commerce', 'cw_package_save', { p_id: null, p_name: pkg.name, p_price: Number(pkg.price), p_minutes: Number(pkg.minutes) }); toast.success('Package added'); setPkg({ name: '', price: '', minutes: '20' }); onDone(); } catch (err: any) { setProblem(err.message); } }); };
  const addPlan = (e: FormEvent) => { e.preventDefault(); run(async () => { try { await rpc('commerce', 'cw_plan_save', { p_name: plan.name, p_kind: plan.kind, p_washes: Number(plan.washes), p_days: Number(plan.days), p_price: Number(plan.price), p_package: plan.pkg || null }); toast.success('Plan added'); onDone(); } catch (err: any) { setProblem(err.message); } }); };
  return (
    <div className="stack">
      <section className="card">
        <h2>Wash packages</h2>
        <ul>{data.packages.map((p: any) => <li key={p.id}>{p.name}: {amount(p.price, data.currency)}, about {p.minutes} min</li>)}</ul>
        <form onSubmit={addPkg} className="form-grid">
          <label>Name<input required value={pkg.name} onChange={(e) => setPkg({ ...pkg, name: e.target.value })} placeholder="Full valet" /></label>
          <label>Price<input required type="number" inputMode="decimal" step="0.01" min="0" value={pkg.price} onChange={(e) => setPkg({ ...pkg, price: e.target.value })} /></label>
          <label>Minutes<input type="number" inputMode="numeric" min="1" value={pkg.minutes} onChange={(e) => setPkg({ ...pkg, minutes: e.target.value })} /></label>
          <div className="form-actions"><button disabled={busy}>Add package</button></div>
        </form>
      </section>
      <section className="card">
        <h2>Punch cards and memberships</h2>
        <ul>{data.plans.map((p: any) => <li key={p.id}>{p.name}: {p.kind === 'punch' ? `${p.washes} washes` : 'unlimited washes'} over {p.days} days for {amount(p.price, data.currency)}{p.package ? ` (${p.package} only)` : ''}</li>)}</ul>
        <form onSubmit={addPlan} className="form-grid">
          <label>Name<input required value={plan.name} onChange={(e) => setPlan({ ...plan, name: e.target.value })} placeholder="10-wash card" /></label>
          <label>Type<select value={plan.kind} onChange={(e) => setPlan({ ...plan, kind: e.target.value })}><option value="punch">Punch card</option><option value="unlimited">Unlimited membership</option></select></label>
          {plan.kind === 'punch' && <label>Washes<input type="number" inputMode="numeric" min="1" value={plan.washes} onChange={(e) => setPlan({ ...plan, washes: e.target.value })} /></label>}
          <label>Valid for (days)<input type="number" inputMode="numeric" min="1" value={plan.days} onChange={(e) => setPlan({ ...plan, days: e.target.value })} /></label>
          <label>Price<input required type="number" inputMode="decimal" step="0.01" min="0" value={plan.price} onChange={(e) => setPlan({ ...plan, price: e.target.value })} /></label>
          <label>Covers<select value={plan.pkg} onChange={(e) => setPlan({ ...plan, pkg: e.target.value })}><option value="">Any package</option>{data.packages.map((p: any) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label>
          <div className="form-actions"><button disabled={busy}>Add plan</button></div>
        </form>
        <p className="muted small">Card and membership sales are booked as income when sold.</p>
      </section>
      {problem && <p className="error" role="alert">{problem}</p>}
    </div>
  );
}
