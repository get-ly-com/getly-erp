import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import shopCss from '@/styles/shop.module.css';
import ErrorNotice from '@/components/ErrorNotice';
import { BarChart } from '@/components/ui/DataViz';
import ShopNav, { Attention, amount } from '@/components/ShopNav';
import DeliveryRouteCost from '@/components/DeliveryRouteCost';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { downloadCsv, parseCsv } from '@/lib/csv';
import { rows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';
import FreightShareCard from '@/components/FreightShareCard';
import ShippingRecoveryCard from '@/components/ShippingRecoveryCard';
import { CourierTrackingFields, EditCourier, ImportTracking, UpdateShipment, stageBadge } from '@/components/ShipmentTracking';

export default function ShopShipping() {
  return <AppShell><ShippingApp /></AppShell>;
}

const FLAG: Record<string, [string, string]> = {
  ok: ['paid', 'Matches'], short: ['cancelled', 'Short'], over: ['pending', 'Paid too much'], unknown: ['void', 'Not one of ours'],
  already_paid: ['void', 'Already paid'], duplicate: ['void', 'Twice in file'], returned: ['void', 'Was returned']
};

const esc = (value: unknown) => String(value ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c] as string));

// Code 39 barcode as inline SVG, so the AWB scans on any label printer or courier handset
const C39: Record<string, string> = {
  '0': 'nnnwwnwnn', '1': 'wnnwnnnnw', '2': 'nnwwnnnnw', '3': 'wnwwnnnnn', '4': 'nnnwwnnnw', '5': 'wnnwwnnnn', '6': 'nnwwwnnnn', '7': 'nnnwnnwnw',
  '8': 'wnnwnnwnn', '9': 'nnwwnnwnn', A: 'wnnnnwnnw', B: 'nnwnnwnnw', C: 'wnwnnwnnn', D: 'nnnnwwnnw', E: 'wnnnwwnnn', F: 'nnwnwwnnn',
  G: 'nnnnnwwnw', H: 'wnnnnwwnn', I: 'nnwnnwwnn', J: 'nnnnwwwnn', K: 'wnnnnnnww', L: 'nnwnnnnww', M: 'wnwnnnnwn', N: 'nnnnwnnww',
  O: 'wnnnwnnwn', P: 'nnwnwnnwn', Q: 'nnnnnnwww', R: 'wnnnnnwwn', S: 'nnwnnnwwn', T: 'nnnnwnwwn', U: 'wwnnnnnnw', V: 'nwwnnnnnw',
  W: 'wwwnnnnnn', X: 'nwnnwnnnw', Y: 'wwnnwnnnn', Z: 'nwwnwnnnn', '-': 'nwnnnnwnw', '*': 'nwnnwnwnn'
};
function barcode(text: string) {
  const chars = `*${text.toUpperCase().replace(/[^0-9A-Z-]/g, '')}*`.split('');
  let x = 0; const bars: string[] = [];
  for (const ch of chars) {
    const p = C39[ch]; if (!p) continue;
    p.split('').forEach((w, i) => { const width = w === 'w' ? 3 : 1; if (i % 2 === 0) bars.push(`<rect x="${x}" y="0" width="${width}" height="50"/>`); x += width; });
    x += 1;
  }
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${x} 50" preserveAspectRatio="none" style="width:100%;height:56px">${bars.join('')}</svg>`;
}

// 4 x 6 inch labels, one per page, printed through the browser
function printLabels(list: any[], shop: string, currency: string) {
  const labels = list.map((s) => `
    <section class="label">
      <div class="row"><strong>${esc(s.courier)}</strong><span>${esc(new Date(s.created_at).toLocaleDateString())}</span></div>
      <div class="awb">${barcode(s.awb)}<div class="awbtext">${esc(s.awb)}</div></div>
      <div class="box"><small>Deliver to</small><div class="to">${esc(s.customer_name)}</div>
        <div>${esc(s.address_line1 || '')}${s.address_line2 ? `, ${esc(s.address_line2)}` : ''}</div>
        <div>${esc([s.city, s.postcode, s.country].filter(Boolean).join(', '))}</div>
        ${s.phone ? `<div>Phone ${esc(s.phone)}</div>` : ''}</div>
      <div class="cod ${Number(s.cod_amount) > 0 ? '' : 'paid'}">${Number(s.cod_amount) > 0 ? `COLLECT CASH ${esc(amount(s.cod_amount, currency))}` : 'PREPAID · DO NOT COLLECT'}</div>
      <div class="row small"><span>Order #${esc(s.number)}</span><span>${esc(s.pieces)} pc${Number(s.pieces) > 1 ? 's' : ''}${s.weight_kg ? ` · ${esc(Number(s.weight_kg))} kg` : ''}</span></div>
      <div class="small items">${esc(s.items || '')}</div>
      <div class="small">From ${esc(shop)}</div>
    </section>`).join('');
  const html = `<!doctype html><html><head><meta charset="utf-8"><title>Shipping labels</title><style>
    @page{size:4in 6in;margin:0}body{margin:0;font:12px/1.35 system-ui,sans-serif;color:#000}
    .label{width:4in;height:6in;box-sizing:border-box;padding:.2in;display:flex;flex-direction:column;gap:8px;page-break-after:always;overflow:hidden}
    .row{display:flex;justify-content:space-between}.awb{text-align:center}.awbtext{font:700 18px/1.2 monospace;letter-spacing:2px}
    .box{border:2px solid #000;padding:8px}.to{font-size:18px;font-weight:700}small{text-transform:uppercase;font-size:10px}
    .cod{border:3px solid #000;padding:8px;text-align:center;font-size:20px;font-weight:800}.cod.paid{font-size:14px;border-style:dashed}
    .small{font-size:11px}.items{max-height:.9in;overflow:hidden}
  </style></head><body>${labels}</body></html>`;
  const win = window.open('', '_blank', 'width=480,height=720');
  if (!win) return false;
  win.document.open(); win.document.write(html); win.document.close(); win.focus();
  win.setTimeout(() => win.print(), 200);
  return true;
}

function ShippingApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [open, setOpen] = useState<{ kind: 'courier' | 'book' | 'remit' | 'review' | 'update' | 'track' | 'edit-courier'; id?: string; order?: any; item?: any } | null>(null);
  const [picked, setPicked] = useState<string[]>([]);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc('commerce', 'courier_data')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const act = async (id: string, action: string, ok: string, ask?: string) => {
    if (ask && !(await confirmDialog(ask))) return;
    return run(async () => {
      try { await rpc('commerce', 'shipment_action', { p_id: id, p_action: action }); toast.success(ok); load(); }
      catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
    });
  };
  const print = (list: any[]) => { if (!printLabels(list, data.shop_name, data.currency)) toast.error('Allow pop-ups to print labels'); };

  const head = (
    <div className="page-head">
      <div>
        <h1>Shipping and cash on delivery</h1>
        <p className="muted">Print courier labels with the tracking number and the cash to collect, then match each courier’s remittance file to your cash-on-delivery orders.</p>
      </div>
      {canEdit && <div style={{ display: 'flex', gap: 8 }}>
        <button type="button" onClick={() => setOpen({ kind: 'courier' })}>Add a courier</button>
        <button type="button" disabled={!data?.couriers?.length} onClick={() => setOpen({ kind: 'track' })}>Import tracking</button>
        <button type="button" className="primary" disabled={!data?.couriers?.length} onClick={() => setOpen({ kind: 'remit' })}>Import remittance</button>
      </div>}
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Shipping didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><ShopNav />{head}<SkeletonTable rows={5} columns={6} /></div>;
  const cur = data.currency;
  const live = data.shipments.filter((s: any) => s.status === 'booked' || s.status === 'delivered');

  const byStatus = data.shipments.reduce((m: Record<string, number>, sh: any) => { m[sh.status] = (m[sh.status] || 0) + 1; return m; }, {});
  const toCheck = data.remittances.reduce((n: number, r: any) => n + Number(r.problems || 0), 0);
  const drafts = data.remittances.filter((r: any) => r.status !== 'posted').length;
  return (
    <div className="stack">
      <ShopNav />
      {head}
      <Attention clear="Nothing waiting to ship and every remittance is posted." items={[
        data.couriers.length === 0 && { label: 'No courier added yet, so labels can’t be booked', tone: 'danger' },
        Number(data.failed_count) > 0 && { label: `${data.failed_count} ${Number(data.failed_count) === 1 ? 'delivery' : 'deliveries'} failed and need a rebook or a call`, tone: 'danger' },
        Number(data.late_count) > 0 && { label: `${data.late_count} ${Number(data.late_count) === 1 ? 'shipment is' : 'shipments are'} past the date the shopper was told`, tone: 'warn' },
        data.to_ship.length > 0 && { label: `${data.to_ship.length} ${data.to_ship.length === 1 ? 'order' : 'orders'} ready to ship`, tone: 'warn', cta: 'Book below' },
        toCheck > 0 && { label: `${toCheck} remittance ${toCheck === 1 ? 'line' : 'lines'} don’t match what was expected`, tone: 'danger', cta: 'Review below' },
        drafts > 0 && { label: `${drafts} ${drafts === 1 ? 'remittance' : 'remittances'} not posted to the books yet`, tone: 'warn' },
        Number(data.cod_outstanding) > 0 && { label: `${amount(data.cod_outstanding, cur)} cash on delivery still owed by couriers`, tone: 'warn' }
      ]} />
      {account?.isManager && <DeliveryRouteCost tenant={account.tenantId} canEdit={canEdit} />}
      {account?.isManager && account.tenantId && <FreightShareCard tenant={account.tenantId} />}
      {account?.isManager && <ShippingRecoveryCard />}
      {data.shipments.length > 0 && (
        <section className="card" aria-label="Shipments by status">
          <h2 className={shopCss.title}>Shipments by status <span className="muted small">{data.shipments.length} in all</span></h2>
          <BarChart label="Number of shipments in each status" fmt={(n) => `${n} ${n === 1 ? 'parcel' : 'parcels'}`} axisFmt={(n) => String(Math.round(n))}
            rows={Object.entries(byStatus).map(([k, v]) => ({ key: k, label: k.replace(/_/g, ' ').replace(/^./, (c) => c.toUpperCase()), value: Number(v) }))}
            summary={<><b>{byStatus.booked || 0}</b> with couriers now</>} />
        </section>
      )}
      <div className="stats">
        <div className="card"><div className="muted small">Ready to ship</div><strong>{data.to_ship.length}</strong></div>
        <div className="card"><div className="muted small">With couriers</div><strong>{data.shipments.filter((s: any) => s.status === 'booked').length}</strong></div>
        <div className="card"><div className="muted small">Cash couriers still owe you</div><strong>{amount(data.cod_outstanding, cur)}</strong></div>
      </div>

      <section className="card">
        <h2>Ready to ship</h2>
        {data.couriers.length === 0 && <p className="muted">Add your courier first (TCS, Leopards, PostEx, Aramex or any other).</p>}
        {data.to_ship.length === 0
          ? <EmptyState compact title="Nothing waiting to ship" line="Online and channel orders show here until they have a label." />
          : (
            <div className={`table-wrap ${shopCss.hide3}`}>
              <table>
                <thead><tr><th>Order</th><th>Customer</th><th>Payment</th><th className="num">Cash to collect</th><th /></tr></thead>
                <tbody>
                  {data.to_ship.map((o: any) => (
                    <tr key={o.id}>
                      <td>#{o.number}</td>
                      <td>{o.customer_name}{o.city && <div className="muted small">{o.city}</div>}</td>
                      <td>{o.payment_method === 'pay_on_delivery' ? 'Cash on delivery' : 'Paid'}</td>
                      <td className="num">{o.payment_method === 'pay_on_delivery' ? amount(o.balance, cur) : '–'}</td>
                      <td>{canEdit && data.couriers.length > 0 && <button type="button" className="small primary" onClick={() => setOpen({ kind: 'book', order: o })}>Book courier</button>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
      </section>

      <section className="card">
        <div className="page-head" style={{ margin: 0 }}>
          <h2>Shipments</h2>
          {picked.length > 0 && <button type="button" onClick={() => print(data.shipments.filter((s: any) => picked.includes(s.id)))}>Print {picked.length} {picked.length === 1 ? 'label' : 'labels'}</button>}
        </div>
        {data.shipments.length === 0
          ? <EmptyState compact title="No shipments yet" line="Book a courier for an order to make its label." />
          : (
            <div className="table-wrap">
              <table>
                <thead><tr>
                  <th><input type="checkbox" aria-label="Pick all live shipments" checked={live.length > 0 && picked.length === live.length} onChange={(e) => setPicked(e.target.checked ? live.map((s: any) => s.id) : [])} /></th>
                  <th>AWB</th><th>Courier</th><th>Order</th><th className="num">COD</th><th className="num">Remitted</th><th>Status</th><th /></tr></thead>
                <tbody>
                  {data.shipments.map((s: any) => {
                    const [tone, label] = stageBadge(s);
                    return (
                      <tr key={s.id}>
                        <td><input type="checkbox" aria-label={`Pick ${s.awb}`} checked={picked.includes(s.id)} onChange={(e) => setPicked(e.target.checked ? [...picked, s.id] : picked.filter((x) => x !== s.id))} /></td>
                        <td><code>{s.awb}</code></td>
                        <td>{s.courier}</td>
                        <td>#{s.number}<div className="muted small">{s.customer_name}</div></td>
                        <td className="num">{Number(s.cod_amount) > 0 ? amount(s.cod_amount, cur) : 'Prepaid'}</td>
                        <td className="num">{Number(s.remitted) + Number(s.courier_fee) > 0 ? <>{amount(s.remitted, cur)}{Number(s.courier_fee) > 0 && <div className="muted small">fee {amount(s.courier_fee, cur)}</div>}</> : ''}</td>
                        <td><span className={`badge ${tone}`}>{label}</span>
                          {s.status === 'booked' && s.expected_date && <div className="muted small">expected {s.expected_date}</div>}
                          {s.status === 'booked' && s.stage === 'failed' && s.fail_reason && <div className="muted small">{s.fail_reason}</div>}
                        </td>
                        <td style={{ whiteSpace: 'nowrap' }}>
                          <button type="button" className="small" onClick={() => print([s])}>Label</button>
                          {canEdit && s.status === 'booked' && <>
                            <button type="button" className="small" disabled={busy} onClick={() => setOpen({ kind: 'update', item: s })}>Update</button>
                            <button type="button" className="small" disabled={busy} onClick={() => act(s.id, 'delivered', 'Marked delivered', Number(s.cod_amount) > 0 ? `Mark ${s.awb} delivered? The invoice is settled into Courier COD Clearing until the courier pays you.` : undefined)}>Delivered</button>
                            <button type="button" className="small" disabled={busy} onClick={() => act(s.id, 'returned', 'Marked returned', `Mark ${s.awb} returned to you?`)}>Returned</button>
                          </>}
                        </td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
          )}
      </section>

      <section className="card">
        <h2>Courier remittances</h2>
        {data.remittances.length === 0
          ? <EmptyState compact title="No remittances yet" line="When a courier pays you for cash-on-delivery parcels, import their file to match it." />
          : (
            <div className={`table-wrap ${shopCss.hide3} ${shopCss.hide4}`}>
              <table>
                <thead><tr><th>Date</th><th>Courier</th><th>Reference</th><th className="num">Lines</th><th className="num">Paid</th><th>Status</th><th /></tr></thead>
                <tbody>
                  {data.remittances.map((r: any) => (
                    <tr key={r.id}>
                      <td>{r.remit_date}</td><td>{r.courier}</td><td>{r.reference}</td><td className="num">{r.lines}{r.problems > 0 && <div className="small" style={{ color: 'var(--danger)' }}>{r.problems} to check</div>}</td>
                      <td className="num">{amount(r.paid, cur)}</td>
                      <td><span className={`badge ${r.status === 'posted' ? 'paid' : 'pending'}`}>{r.status === 'posted' ? 'Posted' : 'Draft'}</span></td>
                      <td><button type="button" className="small" onClick={() => setOpen({ kind: 'review', id: r.id })}>{r.status === 'posted' ? 'View' : 'Review'}</button></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
      </section>

      {data.couriers.length > 0 && (
        <section className="card">
          <h2>Couriers</h2>
          <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
            {data.couriers.map((c: any) => (
              <li key={c.id}>
                <strong>{c.name}</strong> <span className="muted">· labels start {c.awb_prefix}{c.next_awb} · usually {c.default_days ?? 3} days{c.tracking_url ? ' · tracking link set' : ' · no tracking link'}</span>
                {canEdit && <> <button type="button" className="small" onClick={() => setOpen({ kind: 'edit-courier', item: c })}>Edit</button></>}
              </li>
            ))}
          </ul>
          <p className="muted small"> Live booking with courier systems needs their API keys, which ErpJoy doesn’t hold yet: type the courier’s own tracking number when you book, or let ErpJoy number it.</p>
        </section>
      )}

      {open?.kind === 'courier' && <CourierForm onClose={() => setOpen(null)} onDone={() => { setOpen(null); load(); }} />}
      {open?.kind === 'book' && <BookShipment order={open.order} couriers={data.couriers.filter((c: any) => c.is_active)} currency={cur}
        onClose={() => setOpen(null)} onDone={(s) => { setOpen(null); load().then(() => undefined); toast.success(`Booked ${s.awb}`); }} />}
      {open?.kind === 'remit' && <ImportRemittance couriers={data.couriers} onClose={() => setOpen(null)} onDone={(id) => { load(); setOpen({ kind: 'review', id }); }} />}
      {open?.kind === 'update' && <UpdateShipment shipment={open.item} onClose={() => setOpen(null)} onDone={() => { setOpen(null); load(); }} />}
      {open?.kind === 'track' && <ImportTracking couriers={data.couriers} onClose={() => setOpen(null)} onDone={() => { setOpen(null); load(); }} />}
      {open?.kind === 'edit-courier' && <EditCourier courier={open.item} onClose={() => setOpen(null)} onDone={() => { setOpen(null); load(); }} />}
      {open?.kind === 'review' && open.id && <Review id={open.id} currency={cur} onClose={() => setOpen(null)} onDone={() => { setOpen(null); load(); }} />}
    </div>
  );
}

function CourierForm({ onClose, onDone }: { onClose: () => void; onDone: () => void }) {
  const [form, setForm] = useState({ name: '', account_number: '', awb_prefix: '', tracking_url: '', default_days: '3' });
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try { await rpc('commerce', 'save_courier', { p_id: null, p_data: form }); toast.success('Courier added'); onDone(); }
      catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title="Add a courier" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} required maxLength={80} placeholder="TCS, Leopards, PostEx…" autoFocus /></label>
          <label>Your account number<input value={form.account_number} onChange={(e) => setForm({ ...form, account_number: e.target.value })} maxLength={60} placeholder="Optional" /></label>
          <label>Tracking prefix<input value={form.awb_prefix} onChange={(e) => setForm({ ...form, awb_prefix: e.target.value.toUpperCase() })} maxLength={8} placeholder="AWB" /></label>
          <CourierTrackingFields value={form} onChange={(v) => setForm({ ...form, ...v })} />
        </div>
        {problem && <p className="error">{problem}</p>}
        <div className="form-actions"><button type="submit" className="primary" disabled={busy}>{busy ? 'Saving…' : 'Add courier'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function BookShipment({ order, couriers, currency, onClose, onDone }: { order: any; couriers: any[]; currency: string; onClose: () => void; onDone: (s: any) => void }) {
  const [form, setForm] = useState({ courier: couriers[0]?.id || '', awb: '', weight_kg: '', pieces: '1' });
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try {
        const s = await rpc('commerce', 'book_shipment', { p_order: order.id, p_courier: form.courier, p_data: { awb: form.awb, weight_kg: form.weight_kg || null, pieces: form.pieces || 1 } });
        onDone(s);
      } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title={`Ship order #${order.number}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p>{order.payment_method === 'pay_on_delivery' ? <>The courier collects <strong>{amount(order.balance, currency)}</strong> in cash.</> : 'Already paid. The label says not to collect cash.'}</p>
        <div className="form-grid">
          <label>Courier<select value={form.courier} onChange={(e) => setForm({ ...form, courier: e.target.value })} required>{couriers.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></label>
          <label>Courier’s tracking number<input value={form.awb} onChange={(e) => setForm({ ...form, awb: e.target.value.toUpperCase() })} maxLength={40} placeholder="Leave empty to number it here" /></label>
          <label>Weight (kg)<input type="number" step="0.001" min={0} value={form.weight_kg} onChange={(e) => setForm({ ...form, weight_kg: e.target.value })} /></label>
          <label>Pieces<input type="number" min={1} max={99} value={form.pieces} onChange={(e) => setForm({ ...form, pieces: e.target.value })} /></label>
        </div>
        {problem && <p className="error">{problem}</p>}
        <div className="form-actions"><button type="submit" className="primary" disabled={busy || !form.courier}>{busy ? 'Booking…' : 'Book and make label'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function ImportRemittance({ couriers, onClose, onDone }: { couriers: any[]; onClose: () => void; onDone: (id: string) => void }) {
  const [form, setForm] = useState({ courier: couriers[0]?.id || '', reference: '', date: new Date().toISOString().slice(0, 10) });
  const [lines, setLines] = useState<any[] | null>(null);
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const readFile = async (file: File) => {
    setProblem('');
    const table = parseCsv(await file.text()).filter((r) => r.some((c) => c.trim()));
    const head = (table[0] || []).map((h) => h.trim().toLowerCase().replace(/[^a-z]+/g, '_'));
    const find = (...names: string[]) => head.findIndex((h) => names.some((n) => h === n || h.includes(n)));
    const awb = find('awb', 'tracking', 'cn', 'consignment');
    const paid = find('paid', 'net', 'remit', 'amount');
    const fee = find('fee', 'charge');
    if (awb < 0 || paid < 0) { setProblem('The file needs a tracking number (awb) column and an amount paid column.'); return; }
    setLines(table.slice(1).map((r) => ({ awb: (r[awb] || '').trim(), paid: (r[paid] || '0').replace(/[^0-9.-]/g, ''), fee: fee >= 0 ? (r[fee] || '0').replace(/[^0-9.-]/g, '') : 0 })).filter((l) => l.awb));
  };
  const submit = (e: FormEvent) => {
    e.preventDefault();
    if (!lines?.length) return;
    return run(async () => {
      try { const id = await rpc('commerce', 'import_cod_remittance', { p_courier: form.courier, p_reference: form.reference, p_date: form.date, p_lines: lines }); toast.success('Remittance matched'); onDone(id); }
      catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title="Import a courier remittance" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Courier<select value={form.courier} onChange={(e) => setForm({ ...form, courier: e.target.value })}>{couriers.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></label>
          <label>Remittance reference<input value={form.reference} onChange={(e) => setForm({ ...form, reference: e.target.value })} required maxLength={80} /></label>
          <label>Paid on<input type="date" value={form.date} onChange={(e) => setForm({ ...form, date: e.target.value })} required /></label>
        </div>
        <div className="form-actions"><button type="button" className="small" onClick={() => downloadCsv('cod-remittance-template.csv', [['awb', 'paid', 'fee'], ['TCS100001', 1400, 100]])}>Download template</button></div>
        <label>CSV file<input type="file" accept=".csv,text/csv" onChange={(e) => e.target.files?.[0] && readFile(e.target.files[0])} /></label>
        {lines && <p>{lines.length} parcels found. Nothing posts until you review it.</p>}
        {problem && <p className="error">{problem}</p>}
        <div className="form-actions"><button type="submit" className="primary" disabled={busy || !lines?.length}>{busy ? 'Matching…' : 'Match to orders'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function Review({ id, currency, onClose, onDone }: { id: string; currency: string; onClose: () => void; onDone: () => void }) {
  const account = useAccount();
  const [data, setData] = useState<any>(null);
  const [accounts, setAccounts] = useState<any[]>([]);
  const [bank, setBank] = useState('');
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  useEffect(() => {
    rpc('commerce', 'cod_remittance', { p_id: id }).then(setData).catch((err) => setProblem(err.message));
    rows('accounting', 'accounts', (q: any) => q.eq('is_cash', true).eq('is_active', true).not('code', 'in', '(1270,1280)').order('code'))
      .then((list) => { setAccounts(list); if (list[0]) setBank(list[0].id); }).catch(() => undefined);
  }, [id]);
  if (!data) return <Modal title="Remittance" onClose={onClose}>{problem ? <p className="error">{problem}</p> : <SkeletonTable rows={4} columns={4} />}</Modal>;
  const r = data.remittance;
  const postable = data.lines.filter((l: any) => l.flag === 'ok' || l.flag === 'short');
  const paid = postable.reduce((s: number, l: any) => s + Number(l.paid), 0);
  const fees = postable.reduce((s: number, l: any) => s + Number(l.fee), 0);
  const short = data.lines.filter((l: any) => l.flag === 'short').reduce((s: number, l: any) => s + Number(l.expected) - Number(l.paid) - Number(l.fee), 0);
  const isAdmin = account?.role === 'owner' || account?.role === 'admin';
  const post = async () => {
    if (!(await confirmDialog(`Post ${postable.length} parcels? ${amount(paid, currency)} to the bank and ${amount(fees, currency)} courier fees will clear Courier COD Clearing. This posts to your books.`))) return;
    return run(async () => {
      try { const res = await rpc('commerce', 'post_cod_remittance', { p_id: id, p_account: bank }); toast.success(`${res.posted} parcels posted`, Number(res.shortfall) > 0 ? { detail: `${amount(res.shortfall, currency)} is still owed by the courier` } : undefined); onDone(); }
      catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title={`${data.courier} remittance ${r.reference}`} onClose={onClose}>
      <div className="stack">
        <div className={`table-wrap ${shopCss.hide5}`} style={{ maxHeight: 340, overflowY: 'auto' }}>
          <table>
            <thead><tr><th>AWB</th><th>Order</th><th className="num">Expected</th><th className="num">Paid</th><th className="num">Fee</th><th>Check</th></tr></thead>
            <tbody>
              {data.lines.map((l: any) => {
                const [tone, label] = FLAG[l.flag] || ['', l.flag];
                return (
                  <tr key={l.id}>
                    <td><code>{l.awb}</code></td><td>{l.number ? `#${l.number} ${l.customer_name}` : ''}</td>
                    <td className="num">{l.expected != null ? amount(l.expected, currency) : ''}</td><td className="num">{amount(l.paid, currency)}</td><td className="num">{amount(l.fee, currency)}</td>
                    <td><span className={`badge ${tone}`}>{label}</span></td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
        <p className="small">{postable.length} parcels can post: {amount(paid, currency)} paid, {amount(fees, currency)} fees{short > 0 && <>, <strong>{amount(short, currency)} short</strong> (stays owed by the courier)</>}. Lines marked anything else are not posted; raise them with the courier.</p>
        {r.status === 'draft' && isAdmin && postable.length > 0 && (
          <label>Paid into<select value={bank} onChange={(e) => setBank(e.target.value)}>{accounts.map((a) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}</select></label>
        )}
        {r.status === 'draft' && !isAdmin && <p className="muted small">An owner or admin posts remittances.</p>}
        {problem && <p className="error">{problem}</p>}
        <div className="form-actions">
          {r.status === 'draft' && isAdmin && postable.length > 0 && <button type="button" className="primary" disabled={busy || !bank} onClick={post}>{busy ? 'Posting…' : 'Post to the books'}</button>}
          <button type="button" onClick={onClose}>Close</button>
        </div>
      </div>
    </Modal>
  );
}
