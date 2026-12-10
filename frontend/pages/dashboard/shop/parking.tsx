import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import shopCss from '@/styles/shop.module.css';
import Stat from '@/components/ui/Stat';
import { CompareBars } from '@/components/ui/DataViz';
import ShopNav, { Attention, amount } from '@/components/ShopNav';
import { ScanWithCamera } from '@/components/BarcodeScanner';
import { toast } from '@/components/Toast';
import { LoadState, MethodSelect, QrCode, Tabs, when } from '@/components/SectorKit';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';
import { SortTh, useSort } from '@/components/AccountingKit';
import { formatDate } from '@/lib/api';
import { count } from '@/lib/format';

// Rows whose listed fields contain the search text (case-insensitive)
const matching = (list: any[], q: string, keys: string[]) => {
  const text = q.trim().toLowerCase();
  return text ? list.filter((row) => keys.some((k) => String(row[k] ?? '').toLowerCase().includes(text))) : list;
};

export default function ShopParking() {
  return <AppShell><ParkingApp /></AppShell>;
}

type View = 'gate' | 'inside' | 'passes' | 'lots';

function ParkingApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [view, setView] = useState<View>('gate');
  const load = useCallback(async () => {
    try { setData(await rpc('commerce', 'pk_overview')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); const id = setInterval(load, 30000); return () => clearInterval(id); }, [load]);
  return (
    <div className="stack">
      <ShopNav />
      <div className="page-head"><div><h1>Parking</h1><p className="muted">Print a QR ticket at entry, scan it at exit and take the fee. Monthly pass holders park free. Takings post to your books.</p></div></div>
      <LoadState error={error} data={data} reload={load} what="Parking">
        {data && <>
          {data.lots.length > 0 && <Attention clear="Every car park has space and no pass ends this week." items={[
            ...data.lots.filter((l: any) => l.capacity > 0 && l.inside / l.capacity >= 0.9).map((l: any) => ({ label: `${l.name} is ${l.inside >= l.capacity ? 'full' : 'almost full'} (${count(l.inside)} of ${count(l.capacity)})`, tone: l.inside >= l.capacity ? 'danger' as const : 'warn' as const })),
            (() => { const n = data.passes.filter((p: any) => p.active && p.valid_to && new Date(p.valid_to).getTime() - Date.now() < 7 * 864e5).length; return n > 0 && { label: `${n} monthly ${n === 1 ? 'pass ends' : 'passes end'} within 7 days`, onClick: () => setView('passes'), cta: 'Renew', tone: 'warn' as const }; })()
          ]} />}
          {data.lots.length > 0 && (
            <section className="card" aria-label="How full each car park is">
              <h2 className={shopCss.title}>How full <span className="muted small">Cars inside now</span></h2>
              <CompareBars rows={data.lots.map((l: any) => ({ label: `${l.name} · ${count(l.inside)}/${count(l.capacity)}`, pct: l.capacity ? (100 * l.inside) / l.capacity : 0, tone: l.capacity && l.inside / l.capacity >= 0.9 ? 'danger' : 'accent' }))} />
            </section>
          )}
          <div className="stats">
            {data.lots.map((l: any) => (
              <Stat key={l.id} label={`${l.name} today`} value={amount(l.today_takings, data.currency)} note={`${count(l.today_exits)} exits`} />
            ))}
          </div>
          {data.lots.length === 0 && <div className="card"><EmptyState compact icon="inbox" title="Add your car park first" line="Set the spaces and the tariff." action={data.can_manage ? { label: 'Add a car park', onClick: () => setView('lots') } : undefined} /></div>}
          <Tabs panelId="parking-panel" label="Parking" value={view} onChange={setView} tabs={[['gate', 'Gate'], ['inside', `Inside (${count(data.inside.length)})`], ['passes', 'Monthly passes'], ['lots', 'Car parks and tariffs']]} />
          <div role="tabpanel" id="parking-panel" aria-labelledby={`parking-panel-tab-${view}`}>
            {view === 'gate' && <Gate data={data} onDone={load} />}
            {view === 'inside' && <Inside data={data} />}
            {view === 'passes' && <Passes data={data} onDone={load} />}
            {view === 'lots' && <Lots data={data} onDone={load} />}
          </div>
        </>}
      </LoadState>
    </div>
  );
}

function printTicket(t: any) {
  const w = window.open('', '_blank', 'width=360,height=520');
  if (!w) return;
  const el = document.getElementById(`qr-${t.code}`);
  const esc = (v: any) => String(v ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c] as string));
  w.document.write(`<!doctype html><title>Ticket ${esc(t.code)}</title><body style="font-family:sans-serif;text-align:center">
    <h2>${esc(t.lot)}</h2>${el ? el.outerHTML : ''}<p style="font-size:20px;letter-spacing:2px"><b>${esc(t.code)}</b></p>
    <p>${esc(t.plate)}</p><p>In: ${new Date(t.entered_at).toLocaleString()}</p><p>Keep this ticket. Show it when you leave.</p>
    <script>window.print()</script></body>`);
  w.document.close();
}

function Gate({ data, onDone }: { data: any; onDone: () => void }) {
  const cur = data.currency;
  const [lot, setLot] = useState(data.lots[0]?.id || '');
  const [plate, setPlate] = useState('');
  const [ticket, setTicket] = useState<any>(null);
  const [code, setCode] = useState('');
  const [quote, setQuote] = useState<any>(null);
  const [method, setMethod] = useState('cash');
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const enter = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { const t = await rpc('commerce', 'pk_enter', { p_lot: lot, p_plate: plate || null }); setTicket(t); setPlate(''); setProblem(''); onDone(); } catch (err: any) { setProblem(err.message); }
    });
  };
  const look = async (c: string) => {
    setCode(c);
    try { setQuote(await rpc('commerce', 'pk_quote', { p_code: c })); setProblem(''); } catch (err: any) { setQuote(null); setProblem(err.message); }
  };
  const exit = async () => {
    if (!(await confirmDialog(Number(quote.fee) > 0 ? `Take ${amount(quote.fee, cur)} by ${method} and open the gate?` : 'No fee. Let the vehicle out?'))) return;
    run(async () => {
      try { const r = await rpc('commerce', 'pk_exit', { p_code: quote.code, p_method: method, p_confirm: true }); toast.success('Vehicle out', { detail: r.invoice_number ? `${amount(r.fee, cur)}, ${r.invoice_number}` : 'No charge' }); setQuote(null); setCode(''); onDone(); } catch (err: any) { setProblem(err.message); }
    });
  };
  const mins = Number(quote?.minutes || 0);
  return (
    <div className="stack">
      <section className="card">
        <h2>Entry</h2>
        <form onSubmit={enter} className="form-grid">
          <label>Car park<select value={lot} onChange={(e) => setLot(e.target.value)}>{data.lots.map((l: any) => <option key={l.id} value={l.id}>{l.name} ({count(l.capacity - l.inside)} free)</option>)}</select></label>
          <label>Vehicle number<input value={plate} onChange={(e) => setPlate(e.target.value)} placeholder="Optional" /></label>
          <div className="form-actions"><button className="primary" disabled={busy || !lot}>Issue ticket</button></div>
        </form>
        {ticket && (
          <div style={{ textAlign: 'center' }}>
            <span id={`qr-${ticket.code}`}><QrCode value={ticket.code} /></span>
            <p><strong>{ticket.code}</strong> {ticket.plate ? `· ${ticket.plate}` : ''} · in at {when(ticket.entered_at)}</p>
            <button type="button" onClick={() => printTicket(ticket)}>Print ticket</button>
          </div>
        )}
      </section>
      <section className="card">
        <h2>Exit</h2>
        <form onSubmit={(e) => { e.preventDefault(); look(code.trim()); }} className="form-grid">
          <label>Ticket code<input value={code} onChange={(e) => setCode(e.target.value)} placeholder="Scan the QR or type the code" /></label>
          <div className="form-actions"><button type="submit">Look up</button><ScanWithCamera onCode={look} /></div>
        </form>
        {quote && (quote.status === 'out' ? <p className="muted">This ticket already left at {when(quote.exited_at)} ({amount(quote.fee, cur)}).</p> : (
          <div className="stack">
            <p>{quote.plate || 'No plate'} · {quote.lot} · in {Math.floor(mins / 60)} h {mins % 60} min{quote.pass_id ? ' · monthly pass' : ''}</p>
            <p><strong>Fee {amount(quote.fee, cur)}</strong></p>
            {Number(quote.fee) > 0 && <div className="form-grid"><MethodSelect value={method} onChange={setMethod} /></div>}
            <div className="form-actions"><button type="button" className="primary" disabled={busy} onClick={exit}>{Number(quote.fee) > 0 ? 'Take payment and let out' : 'Let out'}</button></div>
          </div>
        ))}
      </section>
      {problem && <p className="error" role="alert">{problem}</p>}
    </div>
  );
}

function Inside({ data }: { data: any }) {
  const [find, setFind] = useState('');
  const shown = useMemo(() => matching(data.inside, find, ['code', 'plate', 'lot']), [data.inside, find]);
  const { sorted, sort, toggle } = useSort<any>(shown, (t, key) => t[key]);
  if (data.inside.length === 0) return <section className="card"><EmptyState compact icon="inbox" title="No vehicles inside" line="Tickets issued at the gate show here until the car leaves." /></section>;
  return (
    <section className="card stack">
      <label>Find a vehicle<input type="search" value={find} onChange={(e) => setFind(e.target.value)} placeholder="Ticket, vehicle or car park" /></label>
      {sorted.length === 0 ? <EmptyState compact icon="search" title="No vehicle matches" line={`Nothing inside matches "${find}".`} action={{ label: 'Clear search', onClick: () => setFind('') }} /> : (
        <div className={`table-wrap ${shopCss.hide3}`}><table>
          <thead><tr><SortTh sortKey="code" sort={sort} onSort={toggle}>Ticket</SortTh><SortTh sortKey="plate" sort={sort} onSort={toggle}>Vehicle</SortTh><SortTh sortKey="lot" sort={sort} onSort={toggle}>Car park</SortTh><SortTh sortKey="entered_at" sort={sort} onSort={toggle}>In since</SortTh></tr></thead>
          <tbody>{sorted.map((t: any) => <tr key={t.id}><td>{t.code}</td><td>{t.plate || ''}</td><td>{t.lot}</td><td>{when(t.entered_at)}</td></tr>)}</tbody>
        </table></div>
      )}
    </section>
  );
}

function Passes({ data, onDone }: { data: any; onDone: () => void }) {
  const today = data.today;
  const month = new Date(new Date(today).getTime() + 29 * 86400000).toISOString().slice(0, 10);
  const [f, setF] = useState({ lot: data.lots[0]?.id || '', plate: '', holder: '', phone: '', from: today, to: month, price: '', method: 'cash' });
  const [problem, setProblem] = useState('');
  const [find, setFind] = useState('');
  const shown = useMemo(() => matching(data.passes, find, ['plate', 'holder', 'phone', 'lot']), [data.passes, find]);
  const { busy, run } = useSubmit();
  const submit = async (e: FormEvent) => {
    e.preventDefault();
    if (!(await confirmDialog(`Sell a pass for ${f.plate} from ${f.from} to ${f.to} for ${amount(f.price || 0, data.currency)}?`))) return;
    run(async () => {
      try { await rpc('commerce', 'pk_sell_pass', { p_lot: f.lot, p_plate: f.plate, p_holder: f.holder, p_phone: f.phone || null, p_from: f.from, p_to: f.to, p_price: Number(f.price || 0), p_method: f.method, p_confirm: true }); toast.success('Pass sold'); setF({ ...f, plate: '', holder: '', phone: '' }); onDone(); } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <div className="stack">
      <section className="card">
        <h2>Sell a pass</h2>
        <form onSubmit={submit}>
          <div className="form-grid">
            <label>Car park<select value={f.lot} onChange={(e) => setF({ ...f, lot: e.target.value })}>{data.lots.map((l: any) => <option key={l.id} value={l.id}>{l.name}</option>)}</select></label>
            <label>Vehicle number<input required value={f.plate} onChange={(e) => setF({ ...f, plate: e.target.value })} /></label>
            <label>Holder<input required value={f.holder} onChange={(e) => setF({ ...f, holder: e.target.value })} /></label>
            <label>Phone<input value={f.phone} onChange={(e) => setF({ ...f, phone: e.target.value })} /></label>
            <label>From<input type="date" required value={f.from} onChange={(e) => setF({ ...f, from: e.target.value })} /></label>
            <label>To<input type="date" required value={f.to} onChange={(e) => setF({ ...f, to: e.target.value })} /></label>
            <label>Price ({data.currency})<input type="number" inputMode="decimal" step="0.01" min="0" required value={f.price} onChange={(e) => setF({ ...f, price: e.target.value })} /></label>
            <MethodSelect value={f.method} onChange={(v) => setF({ ...f, method: v })} />
          </div>
          {problem && <p className="error" role="alert">{problem}</p>}
          <div className="form-actions"><button className="primary" disabled={busy || !f.lot}>Sell pass</button></div>
        </form>
      </section>
      <section className="card stack">
        {data.passes.length === 0 ? <EmptyState compact icon="inbox" title="No passes yet" line="Monthly passes you sell show up here." /> : <>
          <label>Find a pass<input type="search" value={find} onChange={(e) => setFind(e.target.value)} placeholder="Vehicle, holder, phone or car park" /></label>
          {shown.length === 0 ? <EmptyState compact icon="search" title="No pass matches" line={`Nothing matches "${find}".`} action={{ label: 'Clear search', onClick: () => setFind('') }} /> : (
            <div className={`table-wrap ${shopCss.hide2} ${shopCss.hide3}`}><table>
              <thead><tr><th>Vehicle</th><th>Holder</th><th>Car park</th><th>Valid</th><th className="num">Price</th><th><span className="sr-only">Status</span></th></tr></thead>
              <tbody>{shown.map((p: any) => <tr key={p.id}><td>{p.plate}</td><td>{p.holder}<div className="muted small">{p.phone || ''}</div></td><td>{p.lot}</td><td>{formatDate(p.valid_from)} to {formatDate(p.valid_to)}</td><td className="num">{amount(p.price, data.currency)}</td><td>{p.active ? <span className="badge paid">Active</span> : <span className="badge">Ended</span>}</td></tr>)}</tbody>
            </table></div>
          )}
        </>}
      </section>
    </div>
  );
}

function Lots({ data, onDone }: { data: any; onDone: () => void }) {
  const [edit, setEdit] = useState<any>(null);
  return (
    <section className="card">
      <div className="page-head"><h2>Car parks</h2>{data.can_manage && <button type="button" className="primary" onClick={() => setEdit({ name: '', capacity: '', hourly_rate: '', daily_max: '', grace_minutes: '10' })}>Add a car park</button>}</div>
      {data.lots.length === 0 ? <EmptyState compact icon="inbox" title="No car parks yet" /> : (
        <div className={`table-wrap ${shopCss.hide4} ${shopCss.hide5}`}><table>
          <thead><tr><th>Name</th><th className="num">Spaces</th><th className="num">Per hour</th><th className="num">Day cap</th><th className="num">Free minutes</th><th /></tr></thead>
          <tbody>{data.lots.map((l: any) => <tr key={l.id}><td>{l.name}</td><td className="num">{count(l.capacity)}</td><td className="num">{amount(l.hourly_rate, data.currency)}</td><td className="num">{l.daily_max == null ? 'None' : amount(l.daily_max, data.currency)}</td><td className="num">{count(l.grace_minutes)}</td>
            <td>{data.can_manage && <button type="button" className="small" onClick={() => setEdit({ ...l, daily_max: l.daily_max ?? '' })}>Edit</button>}</td></tr>)}</tbody>
        </table></div>
      )}
      <p className="muted small">Each started hour is charged at the hourly rate. With a day cap, a full day costs the cap and the rest of the stay is charged by the hour up to the cap again.</p>
      {edit && <LotForm lot={edit} onClose={() => setEdit(null)} onSaved={() => { setEdit(null); onDone(); }} />}
    </section>
  );
}

function LotForm({ lot, onClose, onSaved }: { lot: any; onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState<any>(lot);
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string) => (e: any) => setF({ ...f, [k]: e.target.value });
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('commerce', 'pk_lot_save', { p_id: lot.id || null, p_data: { name: f.name, capacity: f.capacity, hourly_rate: f.hourly_rate, daily_max: f.daily_max, grace_minutes: f.grace_minutes } }); toast.success('Car park saved'); onSaved(); } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title={lot.id ? 'Edit car park' : 'Add a car park'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required value={f.name} onChange={set('name')} /></label>
          <label>Spaces<input required type="number" inputMode="numeric" min="1" value={f.capacity} onChange={set('capacity')} /></label>
          <label>Per hour<input required type="number" inputMode="decimal" step="0.01" min="0" value={f.hourly_rate} onChange={set('hourly_rate')} /></label>
          <label>Day cap (blank for none)<input type="number" inputMode="decimal" step="0.01" min="0" value={f.daily_max} onChange={set('daily_max')} /></label>
          <label>Free minutes<input type="number" inputMode="numeric" min="0" value={f.grace_minutes} onChange={set('grace_minutes')} /></label>
        </div>
        {problem && <p className="error" role="alert">{problem}</p>}
        <div className="form-actions"><button className="primary" disabled={busy}>Save</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
