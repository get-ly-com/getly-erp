import Link from 'next/link';
import { FormEvent, KeyboardEvent, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { ScanWithCamera } from '@/components/BarcodeScanner';
import { celebrate } from '@/components/Celebrate';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import ShopNav, { amount, cents, printReceipt } from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { currentTenantId, rpc } from '@/lib/db';
import { qrSvgPath } from '@/lib/qr';
import { getSupabase } from '@/lib/supabase';
import { QueuedSale, cacheRegister, cachedRegister, dropSale, flushSales, isNetworkError, newSaleId, queueSale, queuedSales } from '@/lib/offlineSales';
import useSubmit from '@/lib/useSubmit';
import core from '@/styles/core.module.css';
import s from '@/styles/shop.module.css';

export default function ShopRegister() {
  return <AppShell><RegisterApp /></AppShell>;
}

type Item = { id: string; name: string; sku?: string; barcode?: string; price: number; quantity: number; unit?: string; tax_rate: number };
type Line = { item: Item; quantity: number; discount: string };
type Mode = 'cash' | 'card' | 'split';

// Same rounding as the invoice: tax per line, the discount's tax rounded on its own
const lineMaths = (line: Line) => {
  const gross = cents(line.quantity * Number(line.item.price));
  const discount = Math.min(Math.max(cents(Number(line.discount) || 0), 0), gross);
  const rate = Number(line.item.tax_rate) || 0;
  const tax = cents(gross * rate / 100) - cents(discount * rate / 100);
  return { gross, discount, net: cents(gross - discount), tax: cents(tax), total: cents(gross - discount + tax) };
};

function RegisterApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [search, setSearch] = useState('');
  const [cart, setCart] = useState<Line[]>([]);
  const [customer, setCustomer] = useState<any>(null);
  const [redeem, setRedeem] = useState('');
  const [mode, setMode] = useState<Mode>('cash');
  const [tendered, setTendered] = useState('');
  const [cardPart, setCardPart] = useState('');
  const [problem, setProblem] = useState('');
  const [done, setDone] = useState<any>(null);
  const [gift, setGift] = useState<GiftApplied | null>(null);
  const [allPct, setAllPct] = useState('');
  const searchBox = useRef<HTMLInputElement>(null);
  const { busy, run } = useSubmit();

  const [waiting, setWaiting] = useState<QueuedSale[]>([]);
  const [cardOn, setCardOn] = useState<{ provider: string; mode: string } | null>(null);
  const [paying, setPaying] = useState<{ id: string; amount: number; pay_url: string | null; detail?: string | null; resolve: (ok: { id: string } | null) => void } | null>(null);
  useEffect(() => {
    rpc<any>('commerce', 'card_connector').then((d) => setCardOn(d?.connector?.is_active ? { provider: d.connector.provider, mode: d.connector.mode } : null)).catch(() => setCardOn(null));
  }, []);
  const [offline, setOffline] = useState(false);
  const load = useCallback(async () => {
    const tenant = await currentTenantId().catch(() => '');
    try {
      const fresh: any = await rpc('commerce', 'register_data');
      // Dishes cooked to order have no stock of their own: their ingredients are taken when they sell
      const cooked: string[] = await rpc<string[]>('commerce', 'made_to_order_items').catch(() => []);
      if (cooked?.length && Array.isArray(fresh?.items)) {
        const set = new Set(cooked);
        fresh.items = fresh.items.map((i: any) => (set.has(i.id) ? { ...i, quantity: 999, cooked: true } : i));
      }
      setData(fresh);
      if (tenant) cacheRegister(tenant, fresh);
      setOffline(false);
      setError('');
    } catch (err: any) {
      // No connection: open the till from the last copy kept on this device
      const saved = tenant && isNetworkError(err) ? cachedRegister(tenant) : null;
      if (saved) { setData(saved); setOffline(true); setError(''); } else setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  // Sales taken offline go up as soon as the connection is back
  useEffect(() => {
    const refresh = () => currentTenantId().then((t) => setWaiting(queuedSales(t))).catch(() => setWaiting(queuedSales()));
    const send = async () => {
      setOffline(navigator.onLine === false);
      if (navigator.onLine === false) return;
      const { sent } = await flushSales();
      refresh();
      if (sent) { toast.success(`${sent} offline ${sent === 1 ? 'sale' : 'sales'} sent`, { detail: 'They are in Orders and the books now.' }); load(); }
    };
    const goneOffline = () => setOffline(true);
    refresh();
    send();
    const timer = window.setInterval(send, 30000);
    window.addEventListener('online', send);
    window.addEventListener('offline', goneOffline);
    window.addEventListener('getly-offline-sales', refresh);
    return () => {
      window.clearInterval(timer);
      window.removeEventListener('online', send);
      window.removeEventListener('offline', goneOffline);
      window.removeEventListener('getly-offline-sales', refresh);
    };
  }, [load]);

  const cur = data?.currency;
  const items: Item[] = data?.items || [];
  const loyalty = data?.loyalty || { points_per_unit: 0, point_value: 0.01 };

  const matches = useMemo(() => {
    const q = search.trim().toLowerCase();
    const list = q ? items.filter((i) => `${i.name} ${i.sku || ''} ${i.barcode || ''}`.toLowerCase().includes(q)) : items;
    return list.slice(0, 60);
  }, [items, search]);

  const inCart = (id: string) => cart.filter((l) => l.item.id === id).reduce((sum, l) => sum + l.quantity, 0);

  const add = (item: Item) => {
    setProblem('');
    if (inCart(item.id) + 1 > Number(item.quantity)) {
      toast.error('Not enough stock', { detail: `Only ${item.quantity} of ${item.name} in stock` });
      return;
    }
    setCart((current) => {
      const at = current.findIndex((l) => l.item.id === item.id);
      if (at >= 0) return current.map((l, i) => (i === at ? { ...l, quantity: l.quantity + 1 } : l));
      return [...current, { item, quantity: 1, discount: '' }];
    });
  };

  const byCode = (code: string) => {
    const value = code.trim().toLowerCase();
    if (!value) return null;
    return items.find((i) => (i.barcode || '').toLowerCase() === value) || items.find((i) => (i.sku || '').toLowerCase() === value) || null;
  };

  const onSearchKey = (event: KeyboardEvent<HTMLInputElement>) => {
    if (event.key !== 'Enter') return;
    event.preventDefault();
    const exact = byCode(search);
    const pick = exact || (matches.length === 1 ? matches[0] : null);
    if (pick) {
      add(pick);
      setSearch('');
    } else if (search.trim()) {
      toast.info('No single match', { detail: 'Pick the product from the list, or check the barcode' });
    }
  };

  const onScan = (code: string) => {
    const found = byCode(code);
    if (found) add(found);
    else toast.error('Barcode not found', { detail: `${code} isn’t on any item in Inventory` });
  };

  const setQty = (index: number, value: number) => {
    setCart((current) => current.map((l, i) => {
      if (i !== index) return l;
      const max = Number(l.item.quantity);
      return { ...l, quantity: Math.max(1, Math.min(999, max, Math.round(value) || 1)) };
    }));
  };

  const maths = cart.map(lineMaths);
  const subtotal = cents(maths.reduce((sum, m) => sum + m.net, 0));
  const discount = cents(maths.reduce((sum, m) => sum + m.discount, 0));
  const tax = cents(maths.reduce((sum, m) => sum + m.tax, 0));
  const total = cents(subtotal + tax);
  const redeemPoints = Math.max(0, Math.floor(Number(redeem) || 0));
  const pointsValue = cents(redeemPoints * Number(loyalty.point_value));
  const dueBeforeGift = cents(Math.max(0, total - pointsValue));
  const giftUsed = gift ? cents(Math.max(0, Math.min(Number(gift.use) || 0, gift.balance, dueBeforeGift))) : 0;
  const due = cents(dueBeforeGift - giftUsed);
  const cardAmount = mode === 'card' ? due : mode === 'split' ? Math.min(cents(Number(cardPart) || 0), due) : 0;
  const cashNeeded = cents(due - cardAmount);
  const cashTaken = cents(Number(tendered) || 0);
  const change = cashNeeded > 0 && cashTaken >= cashNeeded ? cents(cashTaken - cashNeeded) : 0;
  const short = cashNeeded > 0 ? cents(Math.max(0, cashNeeded - cashTaken)) : 0;
  const pointsProblem = redeemPoints > 0 && (!customer ? 'Choose a customer to use points' : redeemPoints > Number(customer.points) ? `${customer.name} has ${customer.points} points` : pointsValue > total ? 'Those points are worth more than the sale' : '');
  const ready = cart.length > 0 && !pointsProblem && short === 0;

  const applyAll = () => {
    const pct = Math.min(100, Math.max(0, Number(allPct) || 0));
    setCart((current) => current.map((l) => ({ ...l, discount: pct ? String(cents(cents(l.quantity * Number(l.item.price)) * pct / 100)) : '' })));
  };

  const quickCash = useMemo(() => {
    if (cashNeeded <= 0) return [];
    const options = new Set<number>([cashNeeded]);
    [5, 10, 20, 50, 100].forEach((step) => options.add(Math.ceil(cashNeeded / step) * step));
    return Array.from(options).sort((a, b) => a - b).slice(0, 5);
  }, [cashNeeded]);

  const reset = () => {
    setCart([]); setCustomer(null); setRedeem(''); setTendered(''); setCardPart(''); setMode('cash'); setProblem(''); setAllPct(''); setGift(null);
  };

  const posCharge = async (body: Record<string, unknown>) => {
    const [{ data: session }, tenant] = await Promise.all([getSupabase().auth.getSession(), currentTenantId()]);
    const response = await fetch('/api/pos/charge', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${session.session?.access_token || ''}` },
      body: JSON.stringify({ tenant, ...body })
    });
    const json = await response.json().catch(() => null);
    if (!response.ok) throw new Error(json?.error || 'The card payment did not start. Please try again.');
    return json;
  };

  // Starts the charge, shows the QR when the provider gives a pay link, and waits for the answer
  const chargeCard = async (amountDue: number, reference: string): Promise<{ id: string } | null> => {
    let phone: string | undefined;
    if (cardOn?.provider === 'mpesa') {
      phone = window.prompt('Customer M-Pesa phone number', '') || '';
      if (!phone.trim()) return null;
    }
    const started = await posCharge({ action: 'start', amount: amountDue, reference, phone });
    if (started.status === 'approved') return { id: started.id };
    if (started.status !== 'pending') throw new Error(started.detail || `The card payment was ${started.status}`);
    return new Promise((resolve) => {
      setPaying({ id: started.id, amount: amountDue, pay_url: started.pay_url, detail: started.detail, resolve });
    });
  };

  const sell = () => run(async () => {
    setProblem('');
    const payments: any[] = [];
    if (cardAmount > 0) payments.push({ method: 'card', amount: cardAmount });
    if (cashNeeded > 0) payments.push({ method: 'cash', tendered: cashTaken });
    const saleData = {
      lines: cart.map((l) => ({ item_id: l.item.id, quantity: l.quantity, discount: lineMaths(l).discount })),
      customer_id: customer?.id || null, redeem_points: redeemPoints, payments
    };
    const id = newSaleId();
    const keepOffline = async () => {
      if (giftUsed > 0) { setProblem('Gift cards need a connection. Take cash, or wait until you are back online.'); return; }
      if (cardAmount > 0) { setProblem('Card payments need a connection. Take cash, or wait until you are back online.'); return; }
      queueSale({ id, tenant: await currentTenantId(), data: saleData, at: new Date().toISOString(), total });
      setDone({ offline: true, number: 'offline', due: total, change: Math.max(0, cents(cashTaken - total)), points_earned: 0 });
      reset();
      setOffline(true);
    };
    if (typeof navigator !== 'undefined' && navigator.onLine === false) { await keepOffline(); return; }
    // With a card provider connected, the card part is charged first; the sale is rung up only once it is approved
    let cardPayment: { id: string } | null = null;
    if (cardOn && cardAmount > 0) {
      try {
        cardPayment = await chargeCard(cardAmount, id);
      } catch (err: any) { setProblem(err.message); return; }
      if (!cardPayment) { setProblem('The card payment did not go through, so the sale was not rung up.'); return; }
    }
    try {
      const result: any = giftUsed > 0
        ? await rpc('commerce', 'register_gift_card_sale', { p_data: { ...saleData, gift_code: gift!.code, gift_amount: giftUsed } })
        : await rpc('commerce', 'restaurant_sale_once', { p_client_id: id, p_data: saleData, p_rung_at: new Date().toISOString() });
      if (cardPayment && result?.id) rpc('commerce', 'link_card_payment', { p_payment: cardPayment.id, p_order: result.id }).catch(() => null);
      setDone(result);
      reset();
      celebrate({});
      load();
    } catch (err: any) {
      if (isNetworkError(err)) await keepOffline();
      else setProblem(err.message);
    }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>Register</h1>
        <p className="muted">Scan or search, take the money, print the receipt. Keeps selling when the internet drops. <span className={s.reader}>{cardOn ? `Card payments: on${cardOn.mode === 'test' ? ' (test mode)' : ''}` : 'Card payments: recorded by hand'}</span></p>
      </div>
      {data?.shift && <Link href="/saas/shop/shifts" className="button">Close register</Link>}
    </div>
  );

  if (error) return <div className="stack"><ShopNav />{head}<div className="card"><EmptyState icon="error" title="The register didn’t load" line={error} action={{ label: 'Try again', onClick: load }} /></div></div>;
  if (!data) return <div className="stack"><ShopNav />{head}<SkeletonTable rows={6} columns={3} /></div>;
  if (!data.shift) return <div className="stack"><ShopNav />{head}<OpenShift canEdit={canEdit} currency={cur} onOpened={load} /></div>;

  const offlineBar = (offline || waiting.length > 0) && (
    <div className="card" role="status">
      <strong>{offline ? 'Offline: sales are kept on this device' : `${waiting.length} offline ${waiting.length === 1 ? 'sale' : 'sales'} waiting to send`}</strong>
      <p className="muted small">
        {waiting.length > 0 ? `${waiting.length} waiting, ${amount(waiting.reduce((n, w) => n + Number(w.total || 0), 0), cur)} in total. ` : ''}
        They send by themselves when the connection is back. Cash only while offline. Don’t clear this browser’s data until they have gone.
      </p>
      {waiting.filter((w) => w.problem).map((w) => (
        <p key={w.id} className="error small">
          Sale from {new Date(w.at).toLocaleString()} ({amount(w.total, cur)}) was refused: {w.problem}{' '}
          <button className="small ghost" onClick={() => { if (window.confirm('Remove this sale from the waiting list? It will not be recorded.')) dropSale(w.id); }}>Remove</button>
        </p>
      ))}
    </div>
  );

  return (
    <div className="stack">
      <ShopNav />
      {head}
      {offlineBar}
      <div className={s.register}>
        <section className="card">
          <div className={s.searchRow}>
            <input ref={searchBox} autoFocus type="search" value={search} onChange={(e) => setSearch(e.target.value)} onKeyDown={onSearchKey}
              placeholder="Scan a barcode or type a name, then press Enter" aria-label="Find a product" />
            <ScanWithCamera onCode={onScan} label="Camera" />
          </div>
          {items.length === 0 ? (
            <EmptyState compact icon="inventory" title="No items to sell" line="Add items with a price in Inventory and they show up here." action={{ label: 'Go to Inventory', href: '/saas/inventory' }} />
          ) : matches.length === 0 ? <p className="empty">Nothing matches “{search}”.</p> : (
            <div className={s.tiles}>
              {matches.map((item) => {
                const left = Number(item.quantity) - inCart(item.id);
                return (
                  <button key={item.id} type="button" className={`${s.tile} always`} disabled={!canEdit || left <= 0} onClick={() => add(item)}>
                    <strong>{item.name}</strong>
                    <span className={s.price}>{amount(item.price, cur)}</span>
                    <small>{left <= 0 ? 'Out of stock' : `${left} in stock`}{item.sku ? ` · ${item.sku}` : ''}</small>
                  </button>
                );
              })}
            </div>
          )}
        </section>

        <aside className={`card ${s.cart}`} aria-label="Sale">
          <CustomerPicker customer={customer} onPick={(c) => { setCustomer(c); setRedeem(''); }} loyaltyOn={Number(loyalty.points_per_unit) > 0} canEdit={canEdit} />

          {cart.length === 0 ? <p className="muted" style={{ margin: 0 }}>Scan or tap a product to start a sale.</p> : (
            <ul className={s.cartLines}>
              {cart.map((line, index) => {
                const m = maths[index];
                return (
                  <li key={line.item.id} className={s.cartLine}>
                    <strong>{line.item.name}</strong>
                    <span className={s.num}>{amount(m.net, cur)}</span>
                    <div className={s.lineTools}>
                      <span className={s.qty}>
                        <button type="button" className="always" aria-label="One less" onClick={() => (line.quantity === 1 ? setCart(cart.filter((_, i) => i !== index)) : setQty(index, line.quantity - 1))}>−</button>
                        <input type="number" min={1} max={line.item.quantity} value={line.quantity} onChange={(e) => setQty(index, Number(e.target.value))} aria-label={`Quantity of ${line.item.name}`} />
                        <button type="button" className="always" aria-label="One more" disabled={line.quantity >= Number(line.item.quantity)} onClick={() => setQty(index, line.quantity + 1)}>+</button>
                      </span>
                      <span className="muted">@ {amount(line.item.price, cur)}</span>
                      <label className={s.inlineCheck}>Discount
                        <input type="number" min="0" step="0.01" max={m.gross} value={line.discount} placeholder="0.00"
                          onChange={(e) => setCart(cart.map((l, i) => (i === index ? { ...l, discount: e.target.value } : l)))} aria-label={`Discount on ${line.item.name}`} />
                      </label>
                      <button type="button" className="ghost small always" onClick={() => setCart(cart.filter((_, i) => i !== index))} aria-label={`Remove ${line.item.name}`}><Icon name="x" size={14} /></button>
                    </div>
                  </li>
                );
              })}
            </ul>
          )}

          {cart.length > 0 && (
            <>
              <div className={s.lineTools}>
                <label className={s.inlineCheck}>Discount the whole sale
                  <input type="number" min="0" max="100" step="1" value={allPct} onChange={(e) => setAllPct(e.target.value)} placeholder="%" aria-label="Discount percent for every line" />
                </label>
                <button type="button" className="small always" onClick={applyAll}>Apply</button>
              </div>

              {customer && Number(loyalty.points_per_unit) > 0 && Number(customer.points) > 0 && (
                <label className={s.inlineCheck}>Use points
                  <input type="number" min="0" max={customer.points} step="1" value={redeem} onChange={(e) => setRedeem(e.target.value)} placeholder="0" style={{ width: 90 }} />
                  <span className="muted small">of {customer.points}, each worth {amount(loyalty.point_value, cur)}</span>
                </label>
              )}

              {canEdit && <GiftCardBox gift={gift} onChange={setGift} maxUse={dueBeforeGift} currency={cur} />}

              <div className={s.totals}>
                <div><span>Subtotal{discount > 0 ? ` (after ${amount(discount, cur)} off)` : ''}</span><span>{amount(subtotal, cur)}</span></div>
                <div><span>Tax</span><span>{amount(tax, cur)}</span></div>
                {pointsValue > 0 && <div><span>Points ({redeemPoints})</span><span>−{amount(pointsValue, cur)}</span></div>}
                {giftUsed > 0 && <div><span>Gift card</span><span>−{amount(giftUsed, cur)}</span></div>}
                <div className={s.grand}><span>To pay</span><span>{amount(due, cur)}</span></div>
              </div>
              {pointsProblem && <p className="error">{pointsProblem}</p>}

              {due > 0 && (
                <>
                  <div className="tabs" role="tablist" aria-label="How they pay">
                    {(['cash', 'card', 'split'] as Mode[]).map((key) => (
                      <button key={key} type="button" className={`always ${mode === key ? 'active' : ''}`} onClick={() => setMode(key)}>
                        {key === 'cash' ? 'Cash' : key === 'card' ? 'Card' : 'Card and cash'}
                      </button>
                    ))}
                  </div>
                  <div className={s.tenders}>
                    {mode !== 'cash' && (
                      <p className="muted small" style={{ margin: 0 }}>Card reader: not connected. Take the card on your own terminal, then record it here.</p>
                    )}
                    {mode === 'split' && (
                      <label className={s.tender}>On card<input type="number" min="0" step="0.01" max={due} value={cardPart} onChange={(e) => setCardPart(e.target.value)} placeholder="0.00" /><span /></label>
                    )}
                    {cashNeeded > 0 && (
                      <>
                        <label className={s.tender}>Cash taken<input type="number" min="0" step="0.01" value={tendered} onChange={(e) => setTendered(e.target.value)} placeholder={cashNeeded.toFixed(2)} /><span className="muted small">needs {amount(cashNeeded, cur)}</span></label>
                        <div className={s.quick}>
                          {quickCash.map((value) => <button key={value} type="button" className="always" onClick={() => setTendered(value.toFixed(2))}>{value === cashNeeded ? 'Exact' : amount(value, cur)}</button>)}
                        </div>
                      </>
                    )}
                    {change > 0 && <div className={s.change}><span>Change to give</span><span>{amount(change, cur)}</span></div>}
                    {short > 0 && cashTaken > 0 && <div className={s.due}><span>Still to take</span><span>{amount(short, cur)}</span></div>}
                  </div>
                </>
              )}

              {problem && <p className="error">{problem}</p>}
              {canEdit && (
                <div className="form-actions">
                  <button type="button" className="primary" disabled={!ready || busy} onClick={sell}>
                    {due === 0 ? 'Complete sale' : mode === 'card' ? `Record card payment of ${amount(due, cur)}` : `Take ${amount(due, cur)}`}
                  </button>
                  <button type="button" onClick={reset}>Clear</button>
                </div>
              )}
            </>
          )}
        </aside>
      </div>

      {paying && <CardPaying payment={paying} currency={cur} check={(pid) => posCharge({ action: 'status', id: pid })}
        onFinish={(ok) => { const finish = paying.resolve; const pid = paying.id; setPaying(null); finish(ok ? { id: pid } : null); }} />}
      {done && <SaleDone sale={done} currency={cur} onClose={() => { setDone(null); searchBox.current?.focus(); }} />}
    </div>
  );
}

function OpenShift({ canEdit, currency, onOpened }: { canEdit: boolean; currency: string; onOpened: () => void }) {
  const [float, setFloat] = useState('100');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('commerce', 'open_shift', { p_float: Number(float) || 0, p_register: null });
        toast.success('Register open', { detail: `Starting with ${amount(Number(float) || 0, currency)} in the drawer` });
        await onOpened();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  if (!canEdit) return <div className="card"><EmptyState icon="money" title="The register is closed" line="Someone who can edit this company needs to open it with the cash in the drawer." /></div>;
  return (
    <form className="card" onSubmit={submit} style={{ maxWidth: 480 }}>
      <h3 className={s.title}>Open the register</h3>
      <p className="muted">Count the cash in the drawer before the first sale. At the end of the day you count it again and we show if it is over or short.</p>
      <div className="form-grid">
        <label>Cash in the drawer ({currency})<input type="number" min="0" max="999999" step="0.01" required value={float} onChange={(e) => setFloat(e.target.value)} autoFocus /></label>
      </div>
      {error && <p className="error">{error}</p>}
      <div className="form-actions"><button className="primary" disabled={busy}>Open register</button></div>
    </form>
  );
}

function CustomerPicker({ customer, onPick, loyaltyOn, canEdit }: { customer: any; onPick: (c: any) => void; loyaltyOn: boolean; canEdit: boolean }) {
  const [open, setOpen] = useState(false);
  const [query, setQuery] = useState('');
  const [found, setFound] = useState<any[] | null>(null);
  const [adding, setAdding] = useState(false);
  const [form, setForm] = useState({ name: '', email: '', phone: '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (!open) return undefined;
    const timer = window.setTimeout(() => {
      rpc('commerce', 'find_customers', { p_search: query || null }).then(setFound).catch(() => setFound([]));
    }, 200);
    return () => window.clearTimeout(timer);
  }, [open, query]);

  const add = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const made = await rpc('commerce', 'add_customer', { p_name: form.name, p_email: form.email || null, p_phone: form.phone || null });
        onPick(made);
        setOpen(false); setAdding(false); setForm({ name: '', email: '', phone: '' });
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <div>
      <div className={s.customerPick}>
        <span>{customer ? <><strong>{customer.name}</strong>{loyaltyOn && <span className="muted small"> · {customer.points} points</span>}</> : <span className="muted">Walk-in customer</span>}</span>
        <span style={{ display: 'flex', gap: 6 }}>
          {customer && <button type="button" className="small ghost always" onClick={() => onPick(null)}>Remove</button>}
          <button type="button" className="small always" onClick={() => setOpen(true)}>{customer ? 'Change' : 'Add customer'}</button>
        </span>
      </div>
      {open && (
        <Modal title="Choose a customer" onClose={() => setOpen(false)}>
          {!adding ? (
            <>
              <input type="search" autoFocus value={query} onChange={(e) => setQuery(e.target.value)} placeholder="Name, email or phone" aria-label="Find a customer" style={{ width: '100%' }} />
              {found === null ? <p className="muted">Looking…</p> : found.length === 0 ? <p className="muted">No customers match.</p> : (
                <ul className={s.found}>
                  {found.map((c) => (
                    <li key={c.id}><button type="button" className="always" onClick={() => { onPick(c); setOpen(false); }}>
                      <span>{c.name}<span className="muted small"> {c.email || c.phone || ''}</span></span>{loyaltyOn && <span className="chip">{c.points} pts</span>}
                    </button></li>
                  ))}
                </ul>
              )}
              <div className="form-actions">
                {canEdit && <button type="button" onClick={() => { setAdding(true); setForm({ ...form, name: query }); }}>New customer</button>}
                <button type="button" onClick={() => setOpen(false)}>Cancel</button>
              </div>
            </>
          ) : (
            <form onSubmit={add}>
              <div className="form-grid">
                <label style={{ gridColumn: '1 / -1' }}>Name<input required maxLength={120} autoFocus value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
                <label>Email<input type="email" maxLength={254} value={form.email} onChange={(e) => setForm({ ...form, email: e.target.value })} /></label>
                <label>Phone<input type="tel" maxLength={40} value={form.phone} onChange={(e) => setForm({ ...form, phone: e.target.value })} /></label>
              </div>
              {error && <p className="error">{error}</p>}
              <div className="form-actions">
                <button className="primary" disabled={busy}>Add customer</button>
                <button type="button" onClick={() => setAdding(false)}>Back</button>
              </div>
            </form>
          )}
        </Modal>
      )}
    </div>
  );
}

function CardPaying({ payment, currency, check, onFinish }: { payment: { id: string; amount: number; pay_url: string | null; detail?: string | null }; currency: string; check: (id: string) => Promise<any>; onFinish: (ok: boolean) => void }) {
  const [status, setStatus] = useState('pending');
  const [detail, setDetail] = useState(payment.detail || '');
  const qr = useMemo(() => { try { return payment.pay_url ? qrSvgPath(payment.pay_url) : null; } catch { return null; } }, [payment.pay_url]);
  useEffect(() => {
    let live = true;
    let timer = 0;
    const tick = async () => {
      try {
        const r = await check(payment.id);
        if (!live) return;
        setStatus(r.status);
        if (r.status === 'approved') { onFinish(true); return; }
        if (r.status !== 'pending') { setDetail(r.detail || ''); return; }
      } catch (err: any) { if (live) setDetail(err.message); }
      if (live) timer = window.setTimeout(tick, 3000);
    };
    timer = window.setTimeout(tick, 2500);
    return () => { live = false; window.clearTimeout(timer); };
  }, [payment.id]);
  return (
    <Modal title={`Card payment: ${amount(payment.amount, currency)}`} onClose={() => onFinish(false)}>
      <div className={core.payQr}>
        {status === 'pending' && qr && (
          <>
            <svg viewBox={`0 0 ${qr.size} ${qr.size}`} role="img" aria-label="QR code to pay" shapeRendering="crispEdges"><path d={qr.path} fill="#000" /></svg>
            <p>Ask the customer to scan this and pay on their phone.</p>
          </>
        )}
        {status === 'pending' && !qr && <p>{payment.detail ? 'Waiting for the customer to approve on their phone.' : 'Waiting for the customer to pay on the terminal.'}</p>}
        {status === 'pending' && <p className="muted small" role="status">Checking every few seconds. The sale is rung up as soon as the payment is approved.</p>}
        {status !== 'pending' && <p className="error">The payment was {status}{detail ? `: ${detail}` : ''}.</p>}
        {detail && status === 'pending' && <p className="muted small">{detail}</p>}
      </div>
      <div className="form-actions"><button type="button" onClick={() => onFinish(false)}>{status === 'pending' ? 'Cancel card payment' : 'Close'}</button></div>
    </Modal>
  );
}

function SaleDone({ sale, currency, onClose }: { sale: any; currency: string; onClose: () => void }) {
  const { busy, run } = useSubmit();
  const print = () => run(async () => {
    try {
      const detail = await rpc('commerce', 'get_order', { p_order: sale.id });
      if (!printReceipt(detail)) toast.error('The receipt window was blocked', { detail: 'Allow pop-ups for this site, then try again' });
    } catch (err: any) {
      toast.error('Receipt didn’t load', { detail: err.message });
    }
  });
  if (sale.offline) return (
    <Modal title="Sale saved offline" onClose={onClose}>
      <div className={s.totals}>
        <div><span>Paid</span><span>{amount(sale.due, currency)}</span></div>
        {Number(sale.change) > 0 && <div className={s.grand}><span>Change to give</span><span>{amount(sale.change, currency)}</span></div>}
      </div>
      <p className="muted small">It gets its sale number and invoice when the connection is back, and the receipt can be printed from Orders then.</p>
      <div className="form-actions"><button className="primary always" autoFocus onClick={onClose}>New sale</button></div>
    </Modal>
  );
  return (
    <Modal title={`Sale #${sale.number} done`} onClose={onClose}>
      <div className={s.totals}>
        <div><span>Paid</span><span>{amount(sale.due, currency)}</span></div>
        {Number(sale.change) > 0 && <div className={s.grand}><span>Change to give</span><span>{amount(sale.change, currency)}</span></div>}
        {Number(sale.points_earned) > 0 && <div><span>Points earned</span><span>{sale.points_earned}</span></div>}
        <div><span>Invoice</span><span>{sale.invoice_number}</span></div>
      </div>
      <div className="form-actions">
        <button className="primary always" autoFocus onClick={onClose}>New sale</button>
        <button className="always" disabled={busy} onClick={print}>Print receipt</button>
      </div>
    </Modal>
  );
}

// Gift card at checkout: look the code up, show what is left, take up to the amount due
type GiftApplied = { code: string; balance: number; use: string };

function GiftCardBox({ gift, onChange, maxUse, currency }: { gift: GiftApplied | null; onChange: (g: GiftApplied | null) => void; maxUse: number; currency: string }) {
  const [code, setCode] = useState('');
  const [problem, setProblem] = useState('');
  const [looking, setLooking] = useState(false);

  const lookUp = async () => {
    if (!code.trim()) return;
    setProblem(''); setLooking(true);
    try {
      const card: any = await rpc('commerce', 'gift_card_balance', { p_code: code });
      if (card.status !== 'active') setProblem(card.status === 'expired' ? 'That gift card has expired' : card.status === 'used' ? 'That gift card has nothing left on it' : 'That gift card was cancelled');
      else if (Number(card.current_balance) <= 0) setProblem('That gift card has nothing left on it');
      else {
        const balance = Number(card.current_balance);
        onChange({ code: card.code, balance, use: Math.min(balance, maxUse).toFixed(2) });
        setCode('');
      }
    } catch (err: any) {
      setProblem(err.message);
    } finally {
      setLooking(false);
    }
  };

  if (gift) {
    return (
      <div className={s.inlineCheck}>
        <span>Gift card ••{gift.code.slice(-4)}</span>
        <input type="number" min="0.01" step="0.01" max={Math.min(gift.balance, maxUse)} value={gift.use}
          onChange={(e) => onChange({ ...gift, use: e.target.value })} aria-label="Amount to take off the gift card" style={{ width: 100 }} />
        <span className="muted small">of {amount(gift.balance, currency)} left</span>
        <button type="button" className="ghost small always" onClick={() => onChange(null)} aria-label="Remove gift card"><Icon name="x" size={14} /></button>
      </div>
    );
  }
  return (
    <>
      <div className={s.inlineCheck}>
        <span>Gift card</span>
        <input value={code} onChange={(e) => setCode(e.target.value)} placeholder="Enter or scan code" autoComplete="off" aria-label="Gift card code" style={{ width: 170 }}
          onKeyDown={(e) => { if (e.key === 'Enter') { e.preventDefault(); lookUp(); } }} />
        <button type="button" className="small always" onClick={lookUp} disabled={looking || !code.trim()}>Apply</button>
      </div>
      {problem && <p className="error">{problem}</p>}
    </>
  );
}
