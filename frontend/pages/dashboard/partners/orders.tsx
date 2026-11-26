import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { FormEvent, Fragment, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { Facts, rowOpener } from '@/components/AccountingKit';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { Attention, Badge, Failed, FilterBar, Loading, PartnersPage, Stat, StripeNote, cash, matches, useData, useQueryFilter } from '@/components/PartnersKit';
import { BarChart } from '@/components/ui/DataViz';
import Segmented from '@/components/ui/Segmented';
import { toast } from '@/components/Toast';
import { formatDate, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { partnerPost } from '@/lib/partnerApi';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/partners.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Sends Stripe transfers for payouts that are due (all, or one) and reports what happened
async function sendStripeTransfers(payout?: string) {
  const out = await partnerPost<any>('/api/market/connect', { action: 'transfer', ...(payout ? { payout } : {}) });
  const sent = out.results.filter((r: any) => r.status === 'sent');
  const failed = out.results.filter((r: any) => r.status === 'failed');
  const waiting = out.results.filter((r: any) => r.status === 'waiting');
  if (sent.length) toast.success(`${sent.length} ${sent.length === 1 ? 'payout' : 'payouts'} sent by Stripe${out.mode === 'test' ? ' (test mode)' : ''}`, {
    detail: sent.some((r: any) => r.bill_error) ? sent.filter((r: any) => r.bill_error).map((r: any) => `${r.number}: ${r.bill_error}`).join(' · ') : 'Their bills were approved and marked paid.'
  });
  if (failed.length) toast.error(`${failed.length} ${failed.length === 1 ? 'transfer' : 'transfers'} not sent`, { detail: failed.map((r: any) => `${r.number}: ${r.reason}`).join(' · ') });
  if (waiting.length) toast.info(`${waiting.length} waiting for Stripe set-up`, { detail: waiting.map((r: any) => r.reason).join(' · ') });
  return out;
}

export default function MarketplaceOrders() {
  return <AppShell><OrdersApp /></AppShell>;
}

function OrdersApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const manager = !!account?.isManager;
  const { data, error, load } = useData<any>('market', 'seller_data');
  const [adding, setAdding] = useState(false);
  const [paying, setPaying] = useState(false);
  const [open, setOpen] = useState<string | null>(null);
  const [peek, setPeek] = useState<any>(null);
  const { busy, run } = useSubmit();
  const [status, setStatus] = useQueryFilter<'all' | 'paid' | 'refunded'>('status', ['all', 'paid', 'refunded'], 'all');
  const [search, setSearch] = useState('');

  const line = 'Orders from buyers, split per seller, with your fee and what each seller is owed.';
  if (error) return <PartnersPage title="Marketplace orders" line={line}><Failed what="Orders" error={error} retry={load} /></PartnersPage>;
  if (!data) return <PartnersPage title="Marketplace orders" line={line}><Loading stats={4} columns={6} /></PartnersPage>;
  const cur = data.currency;
  const live = data.listings.filter((l: any) => l.status === 'live' && l.seller_status === 'active');
  const paid = data.orders.filter((o: any) => o.status === 'paid');
  const owed = data.sellers.reduce((sum: number, x: any) => sum + Number(x.balance), 0);
  const orders: any[] = data.orders.filter((o: any) => (status === 'all' || o.status === status) && matches(search, o.number, o.buyer_name, o.buyer_email, ...(o.split || []).map((g: any) => g.seller)));
  const clear = () => { setStatus('all'); setSearch(''); };
  const owedTo = data.sellers.filter((x: any) => Number(x.balance) > 0);
  const draftPayouts = data.payouts.filter((p: any) => p.status === 'billed' && p.bill_status && p.bill_status !== 'paid');
  // Sales by seller, so the biggest earners (and the biggest payouts coming) are plain to see
  const bySeller = data.sellers.map((x: any) => ({ key: x.id, label: x.name, value: Number(x.gmv) || 0 })).filter((r: any) => r.value > 0)
    .sort((a: any, b: any) => b.value - a.value).slice(0, 8);

  const actions = (
    <>
      {manager && owed > 0 && <button onClick={() => setPaying(true)}>Run payouts</button>}
      {canEdit && live.length > 0 && <button className="primary" onClick={() => setAdding(true)}><Icon name="plus" size={16} /> Record order</button>}
    </>
  );

  const refund = (o: any) => run(async () => {
    if (!(await confirmDialog(`Mark ${o.number} as refunded? Its sales and fees come off the sellers’ balances and stock goes back.`))) return;
    try {
      await rpc('market', 'refund_order', { p_order: o.id });
      toast.success('Order refunded', { detail: `Refund ${cash(o.total, cur)} to ${o.buyer_name} from where they paid` });
      await load();
    } catch (err: any) {
      toast.error('Not refunded', { detail: err.message });
    }
  });
  const sendPayout = (p: any) => run(async () => {
    try { await sendStripeTransfers(p.id); } catch (err: any) { toast.error('Not sent', { detail: err.message }); }
    await load();
  });
  const voidPayout = (p: any) => run(async () => {
    if (!(await confirmDialog(`Void payout ${p.number}? Its draft bill is voided and the sales go back on ${p.seller}’s balance.`))) return;
    try {
      await rpc('market', 'void_payout', { p_payout: p.id });
      toast.success('Payout voided');
      await load();
    } catch (err: any) {
      toast.error('Payout wasn’t voided', { detail: err.message });
    }
  });

  return (
    <PartnersPage title="Marketplace orders" line={line} actions={actions}>
      <Attention clear="Every seller is paid up and every payout bill is paid."
        items={[
          ...(owed > 0 ? [{ key: 'owed', badge: 'Payout due', tone: 'due', text: <>{cash(owed, cur)} is owed to {owedTo.length} {owedTo.length === 1 ? 'seller' : 'sellers'} and isn’t on a payout yet.</>, action: manager ? 'Run payouts' : undefined, onClick: () => setPaying(true) }] : []),
          ...(draftPayouts.length ? [{ key: 'bills', badge: 'Bill unpaid', tone: 'unpaid', text: <>{draftPayouts.length} payout {draftPayouts.length === 1 ? 'bill is' : 'bills are'} waiting to be paid in Accounting.</>, action: 'Open bills', href: '/dashboard/accounting/bills' }] : [])
        ]} />
      <div className="stats">
        <Stat label="Sales (GMV)" value={cash(paid.reduce((sum: number, o: any) => sum + Number(o.total), 0), cur)} note={`${paid.length} paid ${paid.length === 1 ? 'order' : 'orders'}`} />
        <Stat label="Your fees" value={cash(paid.reduce((sum: number, o: any) => sum + Number(o.fees), 0), cur)} note="Kept from each sale" tone="good" />
        <Stat label="Owed to sellers" value={cash(owed, cur)} note="Not on a payout yet" tone={owed ? 'warn' : undefined} />
        <Stat label="Paid out" value={cash(data.payouts.filter((p: any) => p.status === 'billed').reduce((sum: number, p: any) => sum + Number(p.net), 0), cur)} note="On payout bills" href="/dashboard/accounting/bills" />
      </div>

      <StripeNote ready={!!data.stripe_ready} />

      {bySeller.length > 1 && (
        <div className={`card ${s.chartCard}`}>
          <div className={s.cardHead} style={{ margin: 0 }}><h2>Sales by seller</h2></div>
          <BarChart label="Sales by seller" rows={bySeller} fmt={(n) => cash(n, cur)}
            summary={<>Biggest seller: <b>{bySeller[0].label}</b>, {cash(bySeller[0].value, cur)}. The Sellers page lists every seller’s sales.</>} />
        </div>
      )}

      <div className="card">
        <div className={s.cardHead}><h2>Orders</h2></div>
        {data.orders.length > 0 && (
          <div style={{ marginBottom: 'var(--s-3)' }}>
            <FilterBar search={search} onSearch={setSearch} placeholder="Order, buyer or seller" active={status !== 'all' || !!search} onClear={clear} shown={orders.length} noun={['order', 'orders']}>
              <Segmented label="Status" value={status} onChange={setStatus}
                options={(['all', 'paid', 'refunded'] as const).map((st) => ({ value: st, label: `${st === 'all' ? 'All' : st[0].toUpperCase() + st.slice(1)} · ${data.orders.filter((o: any) => st === 'all' || o.status === st).length}` }))} />
            </FilterBar>
          </div>
        )}
        {data.orders.length === 0 ? (
          <EmptyState compact icon="invoice" title="No orders yet" line={live.length ? 'Record an order when a buyer pays. It is split between the sellers on it.' : 'Add an active seller with a live listing first, on Sellers.'}
            action={canEdit && live.length ? { label: 'Record order', onClick: () => setAdding(true) } : { label: 'Go to sellers', href: '/dashboard/partners/sellers' }} />
        ) : orders.length === 0 ? (
          <EmptyState compact icon="search" title="No orders match" line="Try another buyer, seller or status." action={{ label: 'Clear filters', onClick: clear }} />
        ) : (
          <div className={`table-wrap ${s.touch}`}>
            <table>
              <thead><tr><th>Order</th><th>Buyer</th><th className={s.hideSm}>Sellers</th><th className="num">Total</th><th className={`num ${s.hideSm}`}>Fees</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {orders.map((o: any) => (
                  <Fragment key={o.id}>
                    <tr>
                      <td><strong>{o.number}</strong><div className={s.sub}>{formatDate(o.order_date)}</div></td>
                      <td>{o.buyer_name}{o.buyer_email && <div className={s.sub}>{o.buyer_email}</div>}</td>
                      <td className={s.hideSm}>
                        {(o.split || []).map((g: any) => g.seller).join(', ')}
                        <div><button type="button" className="link small" aria-expanded={open === o.id} onClick={() => setOpen(open === o.id ? null : o.id)}>{open === o.id ? 'Hide split' : 'See split'}</button></div>
                      </td>
                      <td className="num">{cash(o.total, o.currency)}</td>
                      <td className={`num ${s.hideSm}`}>{cash(o.fees, o.currency)}</td>
                      <td><Badge status={o.status} />{o.paid_out && <div className={s.sub}>Paid out</div>}</td>
                      <td>{canEdit && o.status === 'paid' && !o.paid_out && <button className="small ghost danger" onClick={() => refund(o)} disabled={busy} aria-label={`Refund ${o.number}`}>Refund</button>}</td>
                    </tr>
                    {open === o.id && (
                      <tr>
                        <td />
                        <td colSpan={6}>
                          <div className={s.split}>
                            <div className={`${s.splitRow} ${s.sub}`}><span>Seller</span><span>Sales</span><span>Fee</span><span>Seller gets</span></div>
                            {(o.split || []).map((g: any) => (
                              <div key={g.seller_id} className={s.splitRow}>
                                <span><strong>{g.seller}</strong> <span className={s.sub}>{g.lines.map((l: any) => `${l.quantity} × ${l.description}`).join(', ')}</span></span>
                                <span>{cash(g.amount, o.currency)}</span><span>{cash(g.fee, o.currency)}</span><span>{cash(g.net, o.currency)}</span>
                              </div>
                            ))}
                          </div>
                        </td>
                      </tr>
                    )}
                  </Fragment>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </div>

      <div className="card">
        <div className={s.cardHead}><h2>Payouts</h2>{!manager && owed > 0 && <span className="muted small">Owners and admins run payouts</span>}</div>
        {data.payouts.length === 0 ? <EmptyState compact icon="money" title="No payouts yet" line="A payout run puts each seller’s balance on one payout and makes a bill for it in Accounting." /> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Payout</th><th>Seller</th><th>Up to</th><th className="num">Sales</th><th className="num">Fees</th><th className="num">Pay seller</th><th>Bill</th><th>Stripe</th><th /></tr></thead>
              <tbody>
                {data.payouts.map((p: any) => (
                  <tr key={p.id} {...rowOpener(() => setPeek(p))} tabIndex={0} aria-label={`Open ${p.number}`} onKeyDown={(e) => { if (e.target === e.currentTarget && (e.key === 'Enter' || e.key === ' ')) { e.preventDefault(); setPeek(p); } }}>
                    <td><strong>{p.number}</strong><div className={s.sub}>{formatDate(p.run_date)}</div></td>
                    <td>{p.seller}</td>
                    <td>{formatDate(p.period_end)}</td>
                    <td className="num">{cash(p.gross, p.currency)}</td>
                    <td className="num">{cash(p.fees, p.currency)}</td>
                    <td className="num"><strong>{cash(p.net, p.currency)}</strong></td>
                    <td>{p.status === 'void' ? <Badge status="void" /> : p.bill_number ? <><Link href="/dashboard/accounting/bills">{p.bill_number}</Link><div className={s.sub}>{p.bill_status}</div></> : '—'}</td>
                    <td>{p.transfer_status === 'sent' ? <><Badge status="paid" label="Sent" />{p.transfer_error ? <div className={s.sub}>{p.transfer_error}</div> : null}</>
                      : p.transfer_status === 'failed' ? <><Badge status="overdue" label="Not sent" /><div className={s.sub}>{p.transfer_error}</div></>
                      : p.transfer_status === 'pending' ? <Badge status="pending" label="Waiting" /> : <span className="muted">—</span>}</td>
                    <td>
                      {manager && p.status === 'billed' && ['pending', 'failed'].includes(p.transfer_status) && <button className="small" onClick={(e) => { e.stopPropagation(); sendPayout(p); }} disabled={busy}>Send by Stripe</button>}
                      {manager && p.status === 'billed' && p.transfer_status !== 'sent' && ['draft', 'void', undefined, null].includes(p.bill_status) && <button className="small ghost" onClick={(e) => { e.stopPropagation(); voidPayout(p); }} disabled={busy}>Void</button>}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
            <Drawer open={!!peek} title={peek?.number} subtitle={peek?.seller} onClose={() => setPeek(null)}
              footer={peek && manager && peek.status === 'billed' && ['draft', 'void', undefined, null].includes(peek.bill_status) ? <button onClick={() => { voidPayout(peek); setPeek(null); }} disabled={busy}>Void payout</button> : undefined}>
              {peek && <Facts items={[
                ['Run on', formatDate(peek.run_date)],
                ['Up to', formatDate(peek.period_end)],
                ['Sales', cash(peek.gross, peek.currency)],
                ['Fees', cash(peek.fees, peek.currency)],
                ['Pay seller', cash(peek.net, peek.currency)],
                ['Bill', peek.bill_number ? <Link href="/dashboard/accounting/bills">{peek.bill_number} · {peek.bill_status}</Link> : null],
                ['Status', <Badge status={peek.status} />],
                ['Stripe transfer', peek.transfer_status ? <>{peek.transfer_status === 'sent' ? `Sent ${peek.stripe_transfer_id}` : peek.transfer_status === 'failed' ? 'Not sent' : 'Waiting'}{peek.transfer_error ? <div className={s.sub}>{peek.transfer_error}</div> : null}</> : null],
              ]} />}
            </Drawer>
          </div>
        )}
      </div>

      {adding && <OrderForm listings={live} onClose={() => setAdding(false)} onSaved={load} />}
      {paying && <PayoutForm data={data} onClose={() => setPaying(false)} onSaved={load} />}
    </PartnersPage>
  );
}

function OrderForm({ listings, onClose, onSaved }: { listings: any[]; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ buyer_name: '', buyer_email: '', order_date: today(), note: '' });
  const [lines, setLines] = useState([{ listing_id: listings[0]?.id || '', quantity: '1', unit_price: '' }]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const setLine = (i: number, key: string, value: string) => setLines((current) => current.map((l, n) => (n === i ? { ...l, [key]: value } : l)));
  const total = lines.reduce((sum, l) => {
    const item = listings.find((x) => x.id === l.listing_id);
    return sum + Number(l.quantity || 0) * Number(l.unit_price || item?.price || 0);
  }, 0);
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('market', 'record_order', { p_data: { ...form, lines } });
        toast.success('Order recorded', { detail: `${cash(total)} from ${form.buyer_name}, split between its sellers` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="Record marketplace order" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Buyer<input required maxLength={160} value={form.buyer_name} onChange={(e) => setForm({ ...form, buyer_name: e.target.value })} /></label>
          <label>Buyer email<input type="email" maxLength={254} value={form.buyer_email} onChange={(e) => setForm({ ...form, buyer_email: e.target.value })} /></label>
          <label>Paid on<input type="date" required max={today()} value={form.order_date} onChange={(e) => setForm({ ...form, order_date: e.target.value })} /></label>
          <div className={s.orderLines}>
            {lines.map((l, i) => {
              const item = listings.find((x) => x.id === l.listing_id);
              return (
                <div key={i} className={s.orderLine}>
                  <label>Listing
                    <select value={l.listing_id} onChange={(e) => setLine(i, 'listing_id', e.target.value)}>
                      {listings.map((x) => <option key={x.id} value={x.id}>{x.title} ({x.seller})</option>)}
                    </select>
                  </label>
                  <label>Quantity<input type="number" min="1" step="1" required value={l.quantity} onChange={(e) => setLine(i, 'quantity', e.target.value)} /></label>
                  <label>Price each<input type="number" min="0" step="0.01" value={l.unit_price} placeholder={item ? String(item.price) : ''} onChange={(e) => setLine(i, 'unit_price', e.target.value)} /></label>
                  {lines.length > 1 ? <button type="button" className="icon-button" aria-label="Remove line" onClick={() => setLines(lines.filter((_, n) => n !== i))}><Icon name="x" size={15} /></button> : <span />}
                </div>
              );
            })}
            <div><button type="button" className="small" onClick={() => setLines([...lines, { listing_id: listings[0]?.id || '', quantity: '1', unit_price: '' }])}><Icon name="plus" size={14} /> Add line</button></div>
          </div>
          <label style={{ gridColumn: '1 / -1' }}>Note<input maxLength={500} value={form.note} onChange={(e) => setForm({ ...form, note: e.target.value })} /></label>
        </div>
        <p className="muted small">Total {cash(total)}. Each seller’s fee is taken from their share at their rate today.</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Record order</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function PayoutForm({ data, onClose, onSaved }: { data: any; onClose: () => void; onSaved: () => void }) {
  const [until, setUntil] = useState(today());
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const owed = data.sellers.filter((x: any) => Number(x.balance) > 0);
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const result: any = await rpc('market', 'run_payouts', { p_until: until });
        if (result.payouts) toast.success(`${result.payouts} ${result.payouts === 1 ? 'payout' : 'payouts'} made`, { detail: `Draft bills for ${cash(result.total)} are waiting in Accounting` });
        else toast.info('Nothing to pay out', { detail: result.held?.length ? 'Only sellers who are verified can be paid out' : 'No paid orders up to that date are waiting' });
        if (result.held?.length) {
          toast.info(`${result.held.length} ${result.held.length === 1 ? 'seller is' : 'sellers are'} on hold`, {
            detail: `Not verified yet: ${result.held.map((h: any) => h.name).join(', ')}. Verify them in Sellers to pay them.`
          });
        }
        if (result.payouts && data.stripe_ready) {
          try { await sendStripeTransfers(); } catch (err: any) { toast.error('Stripe transfers not sent yet', { detail: `${err.message}. Send them from the payouts list.` }); }
        }
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="Run seller payouts" onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted" style={{ marginTop: 0 }}>Each seller with a balance gets one payout for paid orders up to the date you choose, and a draft bill in Accounting to approve and pay.</p>
        <div className={s.rows}>
          {owed.map((x: any) => <div key={x.id} className={s.row}><span>{x.name}{x.kyc_status !== 'verified' && <span className="muted small"> · on hold, not verified</span>}</span><strong className={s.num}>{cash(x.balance, data.currency)}</strong></div>)}
        </div>
        <label style={{ display: 'grid', gap: 6, marginTop: 12 }}>Orders paid up to<input type="date" required max={today()} value={until} onChange={(e) => setUntil(e.target.value)} /></label>
        {!data.payout_account_id && <p className="notice">Choose the expense account for payouts in <Link href="/dashboard/partners/settings">Partners settings</Link> first.</p>}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Make payouts</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
