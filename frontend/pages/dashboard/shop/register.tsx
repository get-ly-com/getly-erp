import Link from 'next/link';
import { FormEvent, KeyboardEvent, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { ScanWithCamera } from '@/components/BarcodeScanner';
import { celebrate } from '@/components/Celebrate';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { TermsFields, defaultTerms } from '@/components/InstalmentTerms';
import Modal from '@/components/Modal';
import NewPrescription from '@/components/NewPrescription';
import ShopNav, { amount, cents, printReceipt } from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { currentTenantId, rpc } from '@/lib/db';
import { qrSvgPath } from '@/lib/qr';
import { orderWithFbr } from '@/lib/fbr/client';
import { ScaleSettings, parseScaleBarcode, samePlu, weighedLine } from '@/lib/scaleLabels';
import { getSupabase } from '@/lib/supabase';
import { QueuedSale, cacheRegister, cachedRegister, dropSale, flushSales, isNetworkError, newSaleId, queueSale, queuedSales } from '@/lib/offlineSales';
import useSubmit from '@/lib/useSubmit';
import { pushMessages } from '@/lib/msgClient';
import { PosFeature, PosProfile, addDays, findFeature, parseFeatures } from '@/lib/posIndustry';
import core from '@/styles/core.module.css';
import s from '@/styles/shop.module.css';
import Segmented from '@/components/ui/Segmented';
import { confirmDialog } from '@/components/ConfirmDialog';
import TipPicker, { NO_TIP, TipValue } from '@/components/TipPicker';
import CustomerDisplayPanel from '@/components/CustomerDisplayPanel';
import type { DisplayDraft } from '@/lib/posDisplay';
import { DEFAULT_TIP_SETTINGS, TipSettings, normaliseSettings, tipBase } from '@/lib/tips';

export default function ShopRegister() {
  return <AppShell><RegisterApp /></AppShell>;
}

type Item = { id: string; name: string; sku?: string; barcode?: string; price: number; quantity: number; unit?: string; tax_rate: number };
// A weighed line comes from a scale label: quantity is in weigh steps and the discount makes it the label price
type Line = { item: Item; quantity: number; discount: string; weighed?: { amount: number; grams: number; code: string }; mods?: Mods };
// Menu options chosen for a line: option ids, what they add to the unit price, and the text for the ticket
type Mods = { ids: string[]; add: number; label: string };
type Mode = 'cash' | 'card' | 'split';

// Same rounding as the invoice: tax per line, the discount's tax rounded on its own
const lineMaths = (line: Line) => {
  const gross = cents(line.quantity * (Number(line.item.price) + (line.mods?.add || 0)));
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
  const [grocery, setGrocery] = useState<any>(null);
  const [pharmacy, setPharmacy] = useState<any>(null);
  const [rxId, setRxId] = useState('');
  const [instalments, setInstalments] = useState(false);
  const [menuGroups, setMenuGroups] = useState<any[]>([]);
  const [choosing, setChoosing] = useState<Item | null>(null);
  const searchBox = useRef<HTMLInputElement>(null);
  const { busy, run } = useSubmit();
  // Industry profile (Shop → Till setup by industry): which extra checks and details this till asks for
  const [profile, setProfile] = useState<PosProfile | null>(null);
  const [extra, setExtra] = useState<Extra>(emptyExtra);
  useEffect(() => { rpc<PosProfile>('commerce', 'pos_profile_get').then(setProfile).catch(() => setProfile(null)); }, []);
  const feats = useMemo(() => parseFeatures(profile?.features), [profile]);

  const [waiting, setWaiting] = useState<QueuedSale[]>([]);
  const [cardOn, setCardOn] = useState<{ provider: string; mode: string } | null>(null);
  const [paying, setPaying] = useState<{ id: string; amount: number; pay_url: string | null; detail?: string | null; resolve: (ok: { id: string } | null) => void } | null>(null);
  useEffect(() => {
    rpc<any>('commerce', 'card_connector').then((d) => setCardOn(d?.connector?.is_active ? { provider: d.connector.provider, mode: d.connector.mode } : null)).catch(() => setCardOn(null));
  }, []);
  const [offline, setOffline] = useState(false);
  const [tipSettings, setTipSettings] = useState<TipSettings>(DEFAULT_TIP_SETTINGS);
  const [tip, setTip] = useState<TipValue>(NO_TIP);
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
      // Scale labels and pharmacy flags: optional, the till works without them
      rpc('commerce', 'grocery_data').then(setGrocery).catch(() => null);
      rpc('commerce', 'pharmacy_catalog').then(setPharmacy).catch(() => null);
      rpc('commerce', 'menu_modifiers_list').then((g: any) => setMenuGroups(Array.isArray(g) ? g : [])).catch(() => null);
      rpc('commerce', 'tip_settings_get').then((t: any) => setTipSettings(normaliseSettings(t))).catch(() => null);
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

  const scaleInfo = useMemo(() => new Map<string, any>((grocery?.items || []).map((g: any) => [g.item_id, g])), [grocery]);
  const drugs = useMemo(() => new Map<string, any>((pharmacy?.drugs || []).map((d: any) => [d.item_id, d])), [pharmacy]);

  // A scale label: find the item by its scale code and add a line priced exactly as the label
  const addScaleLabel = (code: string) => {
    const read = parseScaleBarcode(code, grocery?.scale as ScaleSettings);
    if (!read) return false;
    const item = items.find((i) => samePlu(scaleInfo.get(i.id)?.plu, read.plu));
    const g = item ? scaleInfo.get(item.id) : null;
    if (!item || !g?.by_weight) {
      toast.error('Scale item not found', { detail: `No weighed item has scale code ${read.plu}. Set it under Shop, Scale.` });
      return true;
    }
    if (cart.some((l) => l.weighed?.code === code)) { toast.info('That label is already in this sale'); return true; }
    const line = weighedLine(read, Number(g.price_per_kg), Number(g.step_grams), Number(item.price));
    if (line.steps > 999) { toast.error('Too heavy for one line', { detail: `Use bigger weigh steps for ${item.name} under Shop, Scale.` }); return true; }
    if (inCart(item.id) + line.steps > Number(item.quantity)) {
      toast.error('Not enough stock', { detail: `${item.name}: ${line.grams} g on the label, ${Number(item.quantity) * Number(g.step_grams)} g in stock` });
      return true;
    }
    setProblem('');
    setCart((current) => [...current, { item, quantity: line.steps, discount: line.discount.toFixed(2), weighed: { amount: line.amount, grams: line.grams, code } }]);
    return true;
  };

  const groupsFor = (id: string) => menuGroups.filter((g) => g.item_id === id);
  const add = (item: Item, mods?: Mods) => {
    // A menu item with option groups (size, extras, combo choices) asks for them first
    if (!mods && groupsFor(item.id).length) { setChoosing(item); return; }
    setProblem('');
    if (inCart(item.id) + 1 > Number(item.quantity)) {
      toast.error('Not enough stock', { detail: `Only ${item.quantity} of ${item.name} in stock` });
      return;
    }
    setCart((current) => {
      const key = mods ? mods.ids.slice().sort().join(',') : '';
      const at = current.findIndex((l) => l.item.id === item.id && (l.mods ? l.mods.ids.slice().sort().join(',') : '') === key);
      if (at >= 0 && !current[at].weighed) return current.map((l, i) => (i === at ? { ...l, quantity: l.quantity + 1 } : l));
      return [...current, { item, quantity: 1, discount: '', mods }];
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
    if (addScaleLabel(search)) { setSearch(''); return; }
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
    if (addScaleLabel(code)) return;
    const found = byCode(code);
    if (found) add(found);
    else toast.error('Barcode not found', { detail: `${code} isn’t on any item in Inventory` });
  };

  const setQty = (index: number, value: number) => {
    setCart((current) => current.map((l, i) => {
      if (i !== index || l.weighed) return l;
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
  // Tips: paid the same way as the bill (card, or card part of a split; cash otherwise). Kept apart from the sale.
  const tipsOn = tipSettings.enabled && due > 0;
  const tipMethod: 'cash' | 'card' = mode === 'cash' ? 'cash' : 'card';
  const tipAmount = tipsOn ? cents(tip.amount) : 0;
  const cashTip = tipMethod === 'cash' ? tipAmount : 0;
  const cardTip = tipMethod === 'card' ? tipAmount : 0;
  const cashDue = cents(cashNeeded + cashTip);
  const cashTaken = cents(Number(tendered) || 0);
  const change = cashDue > 0 && cashTaken >= cashDue ? cents(cashTaken - cashDue) : 0;
  const short = cashDue > 0 ? cents(Math.max(0, cashDue - cashTaken)) : 0;
  const pointsProblem = redeemPoints > 0 && (!customer ? 'Choose a customer to use points' : redeemPoints > Number(customer.points) ? `${customer.name} has ${customer.points} points` : pointsValue > total ? 'Those points are worth more than the sale' : '');
  // Prescription medicines need the customer, their prescription and someone with pharmacy access
  const rxLines = cart.filter((l) => drugs.get(l.item.id)?.needs_rx);
  const cdLines = cart.filter((l) => drugs.get(l.item.id)?.controlled);
  const pharmacyProblem = rxLines.length === 0 ? '' : !pharmacy?.level || pharmacy.level === 'read'
    ? 'Prescription medicines can only be sold by pharmacy staff' : !customer ? 'Choose the customer for the prescription' : !rxId ? 'Choose the prescription' : '';
  const ageRule = findFeature(feats, 'age_check');
  const ageProblem = ageRule && cart.length > 0 && !extra.ageChecked ? `Check the customer’s ID: they must be ${ageRule.minAge} or older` : '';
  const ready = cart.length > 0 && !pointsProblem && short === 0 && !pharmacyProblem && !ageProblem;

  const applyAll = () => {
    const pct = Math.min(100, Math.max(0, Number(allPct) || 0));
    setCart((current) => current.map((l) => (l.weighed ? l : { ...l, discount: pct ? String(cents(cents(l.quantity * Number(l.item.price)) * pct / 100)) : '' })));
  };

  const quickCash = useMemo(() => {
    if (cashDue <= 0) return [];
    const options = new Set<number>([cashDue]);
    [5, 10, 20, 50, 100].forEach((step) => options.add(Math.ceil(cashDue / step) * step));
    return Array.from(options).sort((a, b) => a - b).slice(0, 5);
  }, [cashDue]);

  const reset = () => {
    setCart([]); setCustomer(null); setRedeem(''); setRxId(''); setTendered(''); setCardPart(''); setMode('cash'); setProblem(''); setAllPct(''); setGift(null);
    setExtra(emptyExtra); setTip(NO_TIP);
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
    if (cashNeeded > 0) payments.push({ method: 'cash', tendered: cents(cashTaken - cashTip) });
    const saleData = {
      lines: cart.map((l) => ({ item_id: l.item.id, quantity: l.quantity, discount: lineMaths(l).discount, ...(l.mods ? { modifiers: l.mods.ids } : {}) })),
      customer_id: customer?.id || null, redeem_points: redeemPoints, payments
    };
    const id = newSaleId();
    const keepOffline = async () => {
      if (rxLines.length || cdLines.length) { setProblem('Prescription and controlled medicines need a connection, so the register and prescription stay right.'); return; }
      if (giftUsed > 0) { setProblem('Gift cards need a connection. Take cash, or wait until you are back online.'); return; }
      if (extra.ticket || extra.rental) { setProblem('Tickets and rentals need a connection so the customer gets their updates.'); return; }
      if (cardAmount > 0) { setProblem('Card payments need a connection. Take cash, or wait until you are back online.'); return; }
      if (tipAmount > 0) { setProblem('Tips need a connection. Choose No tip, or wait until you are back online.'); return; }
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
        cardPayment = await chargeCard(cents(cardAmount + cardTip), id);
      } catch (err: any) { setProblem(err.message); return; }
      if (!cardPayment) { setProblem('The card payment did not go through, so the sale was not rung up.'); return; }
    }
    try {
      const giftData = giftUsed > 0 ? { ...saleData, gift_code: gift!.code, gift_amount: giftUsed } : saleData;
      // Prescription medicines go through one database call that checks the prescription before the sale is saved
      const result: any = rxLines.length
        ? await rpc('commerce', 'pharmacy_sale', { p_client_id: id, p_data: giftData, p_rung_at: new Date().toISOString(), p_prescription: rxId || null })
        : giftUsed > 0
          ? await rpc('commerce', 'register_gift_card_sale', { p_data: giftData })
          : await rpc('commerce', 'restaurant_sale_once', { p_client_id: id, p_data: saleData, p_rung_at: new Date().toISOString() });
      if (cardPayment && result?.id) rpc('commerce', 'link_card_payment', { p_payment: cardPayment.id, p_order: result.id }).catch(() => null);
      if (result?.id && !rxLines.length && cdLines.length) {
        try {
          await rpc('commerce', 'pharmacy_record_sale', { p_order: result.id, p_prescription: rxId || null });
        } catch (err: any) {
          toast.error('Sale done, but not yet in the pharmacy records', { detail: `${err.message} Open Pharmacy, Controlled drugs to record it.` });
        }
      }
      // Industry details (serials, ID check, tickets, rentals...) go on the sale; then send any receipt or updates now
      const extraData = result?.id ? extraPayload(extra, feats, cart) : null;
      let ticket: string | null = null;
      if (extraData) {
        try {
          const saved: any = await rpc('commerce', 'pos_sale_extras_save', { p_order: result.id, p_data: extraData });
          ticket = saved?.ticket || null;
        } catch (err: any) {
          toast.error('Sale done, but the extra details were not saved', { detail: err.message });
        }
      }
      if (result?.id && tipAmount > 0) {
        try {
          await rpc('commerce', 'record_sale_tip', { p_order: result.id, p_client_id: `${id}_tip`, p_amount: tipAmount, p_method: tipMethod });
        } catch (err: any) {
          toast.error('Sale done, but the tip was not saved', { detail: `${err.message} Give the tip back or note it for the shift.` });
        }
      }
      if (result?.id) pushMessages();
      setDone(result ? { ...result, tip: tipAmount, change: cashTip > 0 ? change : result.change, extra: extraData ? { ...extraData, ticket, receipt_note: profile?.receipt_note || null } : (profile?.receipt_note ? { receipt_note: profile.receipt_note } : null) } : result);
      reset();
      celebrate({});
      load();
    } catch (err: any) {
      if (isNetworkError(err)) await keepOffline();
      else setProblem(err.message);
    }
  });

  const displayDraft: DisplayDraft = {
    phase: done ? 'done' : cart.length > 0 ? 'sale' : 'idle',
    currency: cur || '',
    lines: cart.map((line) => ({ name: line.item.name, quantity: line.quantity, total: lineMaths(line).total })),
    subtotal,
    tax,
    total: done ? Number(done.due) || 0 : total,
    change: done ? Number(done.change) || 0 : 0,
  };

  const head = (
    <div className="page-head">
      <div>
        <h1>Register</h1>
        <p className="muted">Scan or search, take the money, print the receipt. Keeps selling when the internet drops. <span className={s.reader}>{cardOn ? `Card payments: on${cardOn.mode === 'test' ? ' (test mode)' : ''}` : 'Card payments: recorded by hand'}</span></p>
        <p className="muted small">
          {profile?.industry
            ? <>Set up for <Link href="/dashboard/shop/pos-industry">{profile.industry.name}</Link>{Number(profile.open_tickets) > 0 || Number(profile.rentals_out) > 0 ? <> · <Link href="/dashboard/shop/tickets">{Number(profile.open_tickets) || 0} open tickets, {Number(profile.rentals_out) || 0} rentals out</Link></> : null}</>
            : <Link href="/dashboard/shop/pos-industry">Set the till up for your industry</Link>}
        </p>
      </div>
      {data?.shift && <CustomerDisplayPanel shiftId={data.shift.id} draft={displayDraft} />}
      {data?.shift && <Link href="/dashboard/shop/shifts" className="button">Close register</Link>}
    </div>
  );

  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="The register didn’t load" message={error} onRetry={load} /></div>;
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
          <button className="small ghost" onClick={async () => { if ((await confirmDialog('Remove this sale from the waiting list? It will not be recorded.'))) dropSale(w.id); }}>Remove</button>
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
          {(profile?.quick_keys || []).length > 0 && (
            <div className={s.quick} role="group" aria-label="Quick keys">
              {(profile?.quick_keys || []).map((k) => (
                <button key={k} type="button" className={`always small ${search.trim().toLowerCase() === k.toLowerCase() ? 'primary' : ''}`}
                  onClick={() => { setSearch(search.trim().toLowerCase() === k.toLowerCase() ? '' : k); searchBox.current?.focus(); }}>{k}</button>
              ))}
            </div>
          )}
          {items.length === 0 ? (
            <EmptyState compact icon="inventory" title="No items to sell" line="Add items with a price in Inventory and they show up here." action={{ label: 'Go to Inventory', href: '/dashboard/inventory' }} />
          ) : matches.length === 0 ? <EmptyState compact icon="search" title={`Nothing matches “${search}”`} line="Check the spelling or scan the barcode again." action={{ label: 'Clear search', onClick: () => { setSearch(''); searchBox.current?.focus(); } }} /> : (
            <div className={s.tiles}>
              {matches.map((item) => {
                const left = Number(item.quantity) - inCart(item.id);
                return (
                  <button key={item.id} type="button" className={`${s.tile} always`} disabled={!canEdit || left <= 0} onClick={() => add(item)}
                    aria-label={`Add ${item.name}, ${amount(item.price, cur)}, ${left <= 0 ? 'out of stock' : `${left} in stock`}`}>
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
          <CustomerPicker customer={customer} onPick={(c) => { setCustomer(c); setRedeem(''); setGift((g) => (g?.label ? null : g)); }} loyaltyOn={Number(loyalty.points_per_unit) > 0} canEdit={canEdit} />

          <p className="sr-only" role="status" aria-live="polite">{cart.length ? `${cart.length} ${cart.length === 1 ? 'line' : 'lines'} in the sale` : 'Sale is empty'}</p>
          {cart.length === 0 ? <EmptyState compact icon="money" title="New sale" line="Scan or tap a product to start." /> : (
            <ul className={s.cartLines}>
              {cart.map((line, index) => {
                const m = maths[index];
                return (
                  <li key={line.weighed?.code || `${line.item.id}:${line.mods?.ids.join(',') || ''}`} className={s.cartLine}>
                    <strong>{line.item.name}{line.weighed && <span className="muted small"> · {line.weighed.grams} g</span>}{line.mods?.label && <span className="muted small"> · {line.mods.label}</span>}</strong>
                    <span className={s.num}>{amount(m.net, cur)}</span>
                    <div className={s.lineTools}>
                      {line.weighed ? <span className="muted small">Scale label {amount(line.weighed.amount, cur)}</span> : <span className={s.qty}>
                        <button type="button" className="always" aria-label="One less" onClick={() => (line.quantity === 1 ? setCart(cart.filter((_, i) => i !== index)) : setQty(index, line.quantity - 1))}>−</button>
                        <input type="number" min={1} max={line.item.quantity} value={line.quantity} onChange={(e) => setQty(index, Number(e.target.value))} aria-label={`Quantity of ${line.item.name}`} />
                        <button type="button" className="always" aria-label="One more" disabled={line.quantity >= Number(line.item.quantity)} onClick={() => setQty(index, line.quantity + 1)}>+</button>
                      </span>}
                      {!line.weighed && <span className="muted">@ {amount(line.item.price, cur)}</span>}
                      {!line.weighed && <label className={s.inlineCheck}>Discount
                        <input type="number" min="0" step="0.01" max={m.gross} value={line.discount} placeholder="0.00"
                          onChange={(e) => setCart(cart.map((l, i) => (i === index ? { ...l, discount: e.target.value } : l)))} aria-label={`Discount on ${line.item.name}`} />
                      </label>}
                      <button type="button" className="ghost small always" onClick={() => setCart(cart.filter((_, i) => i !== index))} aria-label={`Remove ${line.item.name}`}><Icon name="x" size={14} /></button>
                    </div>
                    {!line.weighed && <Substitutes line={line} drugs={drugs} items={items} currency={cur}
                      onSwap={(next) => setCart(cart.map((l, i) => (i === index ? { item: next, quantity: Math.min(l.quantity, Number(next.quantity)), discount: '' } : l)))} />}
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

              {rxLines.length > 0 && (
                <PrescriptionBox customer={customer} drugs={pharmacy?.drugs || []} level={pharmacy?.level} rxId={rxId} onPick={setRxId}
                  names={rxLines.map((l) => l.item.name)} controlled={cdLines.length > 0} />
              )}
              {rxLines.length === 0 && cdLines.length > 0 && <p className="muted small">Controlled drug: this sale is written to the controlled-drug register.</p>}
              {canEdit && <GiftCardBox gift={gift} onChange={setGift} maxUse={dueBeforeGift} currency={cur} />}
              {canEdit && customer && !gift && <StoreCreditButton customerId={customer.id} maxUse={dueBeforeGift} currency={cur} onUse={setGift} />}
              {feats.length > 0 && <IndustryBox feats={feats} extra={extra} onChange={setExtra} cart={cart} customer={customer} />}

              <div className={s.totals}>
                <div><span>Subtotal{discount > 0 ? ` (after ${amount(discount, cur)} off)` : ''}</span><span>{amount(subtotal, cur)}</span></div>
                <div><span>Tax</span><span>{amount(tax, cur)}</span></div>
                {pointsValue > 0 && <div><span>Points ({redeemPoints})</span><span>−{amount(pointsValue, cur)}</span></div>}
                {giftUsed > 0 && <div><span>{gift?.label || 'Gift card'}</span><span>−{amount(giftUsed, cur)}</span></div>}
                <div className={s.grand}><span>To pay</span><span>{amount(due, cur)}</span></div>
              </div>
              <ErrorNotice message={pointsProblem} />
              <ErrorNotice message={pharmacyProblem} />
              <ErrorNotice message={ageProblem} />

              {due > 0 && (
                <>
                  {tipsOn && (
                    <TipPicker settings={tipSettings} base={tipBase({ net: subtotal, total }, tipSettings.on_pre_tax)} currency={cur}
                      value={tip} onChange={setTip} fixedMethod={tipMethod} />
                  )}
                  {tipAmount > 0 && <div className={s.change}><span>Tip ({tipMethod})</span><span>{amount(tipAmount, cur)}</span></div>}
                  <Segmented label="How they pay" value={mode} onChange={(v) => setMode(v)}
                    options={(['cash', 'card', 'split'] as Mode[]).map((key) => ({ value: key, label: key === 'cash' ? 'Cash' : key === 'card' ? 'Card' : 'Card and cash' }))} />
                  <div className={s.tenders}>
                    {mode !== 'cash' && (
                      <p className="muted small" style={{ margin: 0 }}>Card reader: not connected. Take the card on your own terminal, then record it here.</p>
                    )}
                    {mode === 'split' && (
                      <label className={s.tender}>On card<input type="number" min="0" step="0.01" max={due} value={cardPart} onChange={(e) => setCardPart(e.target.value)} placeholder="0.00" /><span /></label>
                    )}
                    {cashDue > 0 && (
                      <>
                        <label className={s.tender}>Cash taken<input type="number" min="0" step="0.01" value={tendered} onChange={(e) => setTendered(e.target.value)} placeholder={cashDue.toFixed(2)} /><span className="muted small">needs {amount(cashDue, cur)}{cashTip > 0 ? ' with tip' : ''}</span></label>
                        <div className={s.quick}>
                          {quickCash.map((value) => <button key={value} type="button" className="always" onClick={() => setTendered(value.toFixed(2))}>{value === cashDue ? 'Exact' : amount(value, cur)}</button>)}
                        </div>
                      </>
                    )}
                    {change > 0 && <div className={s.change}><span>Change to give</span><span>{amount(change, cur)}</span></div>}
                    {short > 0 && cashTaken > 0 && <div className={s.due}><span>Still to take</span><span>{amount(short, cur)}</span></div>}
                  </div>
                </>
              )}

              <ErrorNotice message={problem} />
              {canEdit && (
                <div className={`form-actions ${s.payBar}`}>
                  <button type="button" className={`primary ${s.payButton}`} disabled={!ready || busy} onClick={sell}>
                    {due === 0 ? 'Complete sale' : mode === 'card' ? `Record card payment of ${amount(cents(due + cardTip), cur)}` : `Take ${amount(cents(due + tipAmount), cur)}`}
                  </button>
                  <button type="button" disabled={busy} onClick={async () => { if (cart.length === 0 || (await confirmDialog('Clear this sale? The items come off the screen.'))) reset(); }}>Clear</button>
                  {account?.isManager && !rxLines.length && !cdLines.length && !gift && !redeemPoints && (
                    <button type="button" onClick={() => setInstalments(true)} title="Owners and admins can sell on credit">Sell on instalments</button>
                  )}
                </div>
              )}
            </>
          )}
        </aside>
      </div>

      {paying && <CardPaying payment={paying} currency={cur} check={(pid) => posCharge({ action: 'status', id: pid })}
        onFinish={(ok) => { const finish = paying.resolve; const pid = paying.id; setPaying(null); finish(ok ? { id: pid } : null); }} />}
      {instalments && (
        <InstalmentSale customer={customer} total={total} currency={cur}
          lines={cart.map((l) => ({ item_id: l.item.id, quantity: l.quantity, discount: lineMaths(l).discount, ...(l.mods ? { modifiers: l.mods.ids } : {}) }))}
          onClose={() => setInstalments(false)}
          onDone={(r) => { setInstalments(false); reset(); load(); toast.success(`Sale #${r.number} on instalments`, { detail: `${r.invoice_number} is in Receivables. Track payments under Shop, Instalments.` }); }} />
      )}
      {choosing && <ModifierPicker item={choosing} groups={groupsFor(choosing.id)} currency={cur} onClose={() => setChoosing(null)}
        onPick={(mods) => { const it = choosing; setChoosing(null); add(it, mods); searchBox.current?.focus(); }} />}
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
      <ErrorNotice message={error} />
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
              <ErrorNotice message={error} />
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
            <svg viewBox={`0 0 ${qr.size} ${qr.size}`} role="img" aria-label="QR code to pay" shapeRendering="crispEdges"><path d={qr.path} fill="var(--text)" /></svg>
            <p>Ask the customer to scan this and pay on their phone.</p>
          </>
        )}
        {status === 'pending' && !qr && <p>{payment.detail ? 'Waiting for the customer to approve on their phone.' : 'Waiting for the customer to pay on the terminal.'}</p>}
        {status === 'pending' && <p className="muted small" role="status">Checking every few seconds. The sale is rung up as soon as the payment is approved.</p>}
        {status !== 'pending' && <ErrorNotice message={`The payment was ${status}${detail ? `: ${detail}` : ''}.`} />}
        {detail && status === 'pending' && <p className="muted small">{detail}</p>}
      </div>
      <div className="form-actions"><button type="button" onClick={() => onFinish(false)}>{status === 'pending' ? 'Cancel card payment' : 'Close'}</button></div>
    </Modal>
  );
}

function SaleDone({ sale, currency, onClose }: { sale: any; currency: string; onClose: () => void }) {
  const { busy, run } = useSubmit();
  // Pakistan FBR POS: report the sale straight away so the FBR number is on the receipt
  const [fbr, setFbr] = useState<any>(null);
  useEffect(() => {
    if (sale.offline || !sale.id) return;
    let live = true;
    orderWithFbr(sale.id).then((d) => { if (live) setFbr(d?.fbr || null); }).catch(() => null);
    return () => { live = false; };
  }, [sale.id, sale.offline]);
  const print = () => run(async () => {
    try {
      const detail = await orderWithFbr(sale.id);
      if (!printReceipt({ ...detail, extra: sale.extra || null })) toast.error('The receipt window was blocked', { detail: 'Allow pop-ups for this site, then try again' });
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
        {Number(sale.tip) > 0 && <div><span>Tip for the team</span><span>{amount(sale.tip, currency)}</span></div>}
        {Number(sale.points_earned) > 0 && <div><span>Points earned</span><span>{sale.points_earned}</span></div>}
        <div><span>Invoice</span><span>{sale.invoice_number}</span></div>
        {sale.extra?.ticket && <div className={s.grand}><span>Ticket</span><span>{sale.extra.ticket}</span></div>}
        {sale.extra?.rental_return_on && <div><span>Due back</span><span>{new Date(sale.extra.rental_return_on).toLocaleDateString()}</span></div>}
        {Number(sale.extra?.warranty_months) > 0 && <div><span>Warranty</span><span>{sale.extra.warranty_months} months</span></div>}
        {fbr && fbr.status !== 'demo' && <div><span>FBR invoice</span><span>{fbr.fbr_number || (fbr.status === 'rejected' ? 'FBR rejected it: see the FBR page' : 'Waiting to report')}</span></div>}
      </div>
      <div className="form-actions">
        <button className="primary always" autoFocus onClick={onClose}>New sale</button>
        <button className="always" disabled={busy} onClick={print}>Print receipt</button>
      </div>
    </Modal>
  );
}

// Gift card at checkout: look the code up, show what is left, take up to the amount due
type GiftApplied = { code: string; balance: number; use: string; label?: string };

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
        <span>{gift.label || `Gift card ••${gift.code.slice(-4)}`}</span>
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
        <input value={code} onChange={(e) => setCode(e.target.value)} placeholder="Scan or type the code" autoComplete="off" aria-label="Gift card code" style={{ width: 170 }}
          onKeyDown={(e) => { if (e.key === 'Enter') { e.preventDefault(); lookUp(); } }} />
        <button type="button" className="small always" onClick={lookUp} disabled={looking || !code.trim()}>Apply</button>
      </div>
      <ErrorNotice message={problem} />
    </>
  );
}

// Store credit for the chosen customer (from refunds). It is spent like a gift card, on this customer's sale only.
function StoreCreditButton({ customerId, maxUse, currency, onUse }: { customerId: string; maxUse: number; currency: string; onUse: (g: GiftApplied) => void }) {
  const [credit, setCredit] = useState<{ code: string; balance: number } | null>(null);
  useEffect(() => {
    setCredit(null);
    rpc('commerce', 'customer_store_credit', { p_customer: customerId })
      .then((c: any) => setCredit(c?.code && Number(c.balance) > 0 ? { code: c.code, balance: Number(c.balance) } : null))
      .catch(() => setCredit(null));
  }, [customerId]);
  if (!credit || maxUse <= 0) return null;
  return (
    <div className={s.inlineCheck}>
      <span>Store credit {amount(credit.balance, currency)}</span>
      <button type="button" className="small always" onClick={() => onUse({ code: credit.code, balance: credit.balance, use: Math.min(credit.balance, maxUse).toFixed(2), label: 'Store credit' })}>Use store credit</button>
    </div>
  );
}

// Generic substitutes: other items with the same active ingredient, strength and form
function Substitutes({ line, drugs, items, currency, onSwap }: { line: Line; drugs: Map<string, any>; items: Item[]; currency: string; onSwap: (item: Item) => void }) {
  const d = drugs.get(line.item.id);
  if (!d?.ingredient) return null;
  const key = (x: any) => `${(x.ingredient || '').trim().toLowerCase()}|${(x.strength || '').trim().toLowerCase()}|${(x.form || '').trim().toLowerCase()}`;
  const options = Array.from(drugs.values())
    .filter((x) => x.item_id !== line.item.id && key(x) === key(d) && Number(x.quantity) > 0)
    .map((x) => ({ drug: x, item: items.find((i) => i.id === x.item_id) }))
    .filter((x): x is { drug: any; item: Item } => !!x.item)
    .sort((a, b) => Number(a.item.price) - Number(b.item.price))
    .slice(0, 3);
  if (!options.length) return null;
  return (
    <div className="muted small" style={{ gridColumn: '1 / -1' }}>
      Same {d.ingredient}{d.strength ? ` ${d.strength}` : ''}:{' '}
      {options.map(({ drug, item }) => {
        const saves = cents((Number(line.item.price) - Number(item.price)) * line.quantity);
        return (
          <button key={item.id} type="button" className="small ghost always" onClick={() => onSwap(item)}>
            {item.name}{drug.is_generic ? ' (generic)' : ''} {amount(item.price, currency)}{saves > 0 ? `, saves ${amount(saves, currency)}` : ''}
          </button>
        );
      })}
    </div>
  );
}

function PrescriptionBox({ customer, drugs, level, rxId, onPick, names, controlled }: { customer: any; drugs: any[]; level?: string | null; rxId: string; onPick: (id: string) => void; names: string[]; controlled: boolean }) {
  const [list, setList] = useState<any[] | null>(null);
  const [adding, setAdding] = useState(false);
  const canUse = level === 'write' || level === 'manage';
  const load = useCallback(() => {
    if (!customer || !canUse) { setList(null); return; }
    rpc<any[]>('commerce', 'pharmacy_prescriptions', { p_customer: customer.id, p_search: null })
      .then((r) => setList((r || []).filter((x) => x.status === 'open' && !x.expired))).catch(() => setList([]));
  }, [customer, canUse]);
  useEffect(() => { load(); onPick(''); }, [load]); // eslint-disable-line react-hooks/exhaustive-deps
  return (
    <div className="card" style={{ padding: 10 }}>
      <strong>Prescription needed</strong> <span className="muted small">for {names.join(', ')}{controlled ? '. Controlled: goes in the register.' : ''}</span>
      {!canUse ? null : !customer ? <p className="muted small" style={{ margin: 0 }}>Add the customer first.</p> : list === null ? <p className="muted small">Looking…</p> : (
        <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap', alignItems: 'center', marginTop: 6 }}>
          <select value={rxId} onChange={(e) => onPick(e.target.value)} aria-label="Prescription">
            <option value="">{list.length ? 'Choose the prescription' : 'No open prescriptions'}</option>
            {list.map((r) => <option key={r.id} value={r.id}>#{r.number} · {r.prescriber} · {r.issued_on}</option>)}
          </select>
          <button type="button" className="small always" onClick={() => setAdding(true)}>New prescription</button>
        </div>
      )}
      {adding && customer && <NewPrescription drugs={drugs} customer={customer} onClose={() => setAdding(false)} onSaved={(rx) => { setAdding(false); load(); window.setTimeout(() => onPick(rx.id), 300); }} />}
    </div>
  );
}

function InstalmentSale({ customer, total, currency, lines, onClose, onDone }: { customer: any; total: number; currency: string; lines: any[]; onClose: () => void; onDone: (r: any) => void }) {
  const [form, setForm] = useState<any>(defaultTerms());
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    if (!(await confirmDialog(`Sell ${amount(total, currency)} to ${customer?.name} on ${form.count} instalments? The goods leave now and the balance is owed.`))) return undefined;
    return run(async () => {
      try { onDone(await rpc('commerce', 'instalment_sale', { p_data: { ...form, customer_id: customer?.id, lines } })); } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title={`Sell on instalments: ${amount(total, currency)}`} onClose={onClose}>
      {!customer ? (
        <><p>Add the customer to the sale first. Instalment sales need a named customer.</p><div className="form-actions"><button type="button" className="primary always" onClick={onClose}>OK</button></div></>
      ) : (
        <form onSubmit={submit}>
          <p className="muted">For <strong>{customer.name}</strong>. The whole sale becomes one invoice in Receivables; the down payment is taken now.</p>
          <TermsFields form={form} setForm={setForm} total={total} currency={currency} />
          {problem && <p className="error">{problem}</p>}
          <div className="form-actions"><button className="primary" disabled={busy}>Start plan and complete sale</button><button type="button" onClick={onClose}>Cancel</button></div>
        </form>
      )}
    </Modal>
  );
}

// Choose a menu item's options: required groups must be picked, add-ons raise the price, combo choices fill the meal
function ModifierPicker({ item, groups, currency, onClose, onPick }: { item: Item; groups: any[]; currency: string; onClose: () => void; onPick: (mods: Mods) => void }) {
  const [chosen, setChosen] = useState<string[]>(() => groups.flatMap((g) => (g.options || []).filter((o: any) => o.active && o.is_default).slice(0, g.max_choices).map((o: any) => o.id)));
  const options = groups.flatMap((g) => (g.options || []).map((o: any) => ({ ...o, group_id: g.id })));
  const inGroup = (g: any) => chosen.filter((id) => (g.options || []).some((o: any) => o.id === id));
  const missing = groups.filter((g) => inGroup(g).length < g.min_choices);
  const add = cents(chosen.reduce((sum, id) => sum + Number(options.find((o) => o.id === id)?.price_add || 0), 0));
  const toggle = (g: any, id: string) => setChosen((now) => {
    if (now.includes(id)) return now.filter((x) => x !== id);
    // A pick-one group swaps the choice; a pick-many group stops at its limit
    if (g.max_choices === 1) return [...now.filter((x) => !(g.options || []).some((o: any) => o.id === x)), id];
    return inGroup(g).length >= g.max_choices ? now : [...now, id];
  });
  const confirm = (e: FormEvent) => {
    e.preventDefault();
    if (missing.length) return;
    const ordered = options.filter((o) => chosen.includes(o.id));
    onPick({ ids: ordered.map((o) => o.id), add, label: ordered.map((o) => o.name).join(', ') });
  };
  return (
    <Modal title={item.name} onClose={onClose}>
      <form className="stack" onSubmit={confirm}>
        {groups.map((g) => (
          <fieldset key={g.id} className="stack" style={{ border: 0, padding: 0, margin: 0 }}>
            <legend><strong>{g.name}</strong> <span className="muted small">{g.min_choices > 0 ? (g.max_choices === 1 ? 'Required, pick one' : `Required, pick ${g.min_choices} to ${g.max_choices}`) : `Optional, up to ${g.max_choices}`}{g.kind === 'combo' ? ' · combo' : ''}</span></legend>
            <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
              {(g.options || []).filter((o: any) => o.active).map((o: any) => (
                <label key={o.id} style={{ display: 'flex', alignItems: 'center', gap: 6, minHeight: 44, padding: '0 10px', border: '1px solid var(--border)', borderRadius: 8 }}>
                  <input type={g.max_choices === 1 ? 'radio' : 'checkbox'} name={`g-${g.id}`} checked={chosen.includes(o.id)} onChange={() => toggle(g, o.id)} />
                  {o.name}{Number(o.price_add) > 0 && <span className="muted"> +{amount(Number(o.price_add), currency)}</span>}
                </label>
              ))}
            </div>
          </fieldset>
        ))}
        {missing.length > 0 && <p className="muted" role="status">Still to choose: {missing.map((g) => g.name).join(', ')}</p>}
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end', alignItems: 'center' }}>
          <span className={s.num} style={{ marginRight: 'auto' }}>{amount(cents(Number(item.price) + add), currency)} each</span>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={missing.length > 0}>Add to sale</button>
        </div>
      </form>
    </Modal>
  );
}

// ---------- Industry details at the till (lib/posIndustry, migration 1573) ----------
type Extra = {
  ageChecked: boolean;
  serials: Record<string, string>;
  warranty: string;
  ticket: boolean;
  ticketDetails: string;
  pickupOn: string;
  rental: boolean;
  returnOn: string;
  measurements: Record<string, string>;
  delivery: boolean;
  deliveryOn: string;
  deliveryAddress: string;
  giftNote: string;
  phone: string;
};
const emptyExtra: Extra = {
  ageChecked: false, serials: {}, warranty: '', ticket: false, ticketDetails: '', pickupOn: '', rental: false, returnOn: '',
  measurements: {}, delivery: false, deliveryOn: '', deliveryAddress: '', giftNote: '', phone: ''
};
const lineKey = (l: Line) => l.weighed?.code || `${l.item.id}:${l.mods?.ids.join(',') || ''}`;

// What the database keeps for this sale, or null when the industry asked for nothing
function extraPayload(e: Extra, feats: PosFeature[], cart: Line[]) {
  const has = (code: string) => !!findFeature(feats, code);
  const serials = has('serials')
    ? cart.flatMap((l) => (e.serials[lineKey(l)] || '').split(',').map((x) => x.trim()).filter(Boolean).map((serial) => ({ item_id: l.item.id, item: l.item.name, serial })))
    : [];
  const warranty = findFeature(feats, 'warranty');
  const ticket = findFeature(feats, 'service_ticket');
  const rental = findFeature(feats, 'rental');
  const age = findFeature(feats, 'age_check');
  const measurements = has('measurements') ? Object.fromEntries(Object.entries(e.measurements).filter(([, v]) => v.trim())) : {};
  const data: Record<string, unknown> = {};
  if (age && e.ageChecked) { data.age_checked = true; data.min_age = age.minAge; }
  if (serials.length) data.serials = serials;
  if (warranty) { const m = e.warranty === '' ? warranty.months : Number(e.warranty); if (m > 0) data.warranty_months = Math.min(240, Math.round(m)); }
  if (ticket && e.ticket) { data.ticket = true; data.ticket_label = ticket.label; data.ticket_details = e.ticketDetails.trim(); data.pickup_on = e.pickupOn || addDays(ticket.days || 3); }
  if (rental && e.rental) data.rental_return_on = e.returnOn || addDays(rental.days || 1);
  if (Object.keys(measurements).length) data.measurements = measurements;
  if (has('delivery') && e.delivery) { data.delivery_on = e.deliveryOn || null; data.delivery_address = e.deliveryAddress.trim(); }
  if (has('gift_note') && e.giftNote.trim()) data.gift_note = e.giftNote.trim();
  if (e.phone.trim()) data.phone = e.phone.trim();
  return Object.keys(data).length ? data : null;
}

function IndustryBox({ feats, extra, onChange, cart, customer }: { feats: PosFeature[]; extra: Extra; onChange: (e: Extra) => void; cart: Line[]; customer: any }) {
  const set = (patch: Partial<Extra>) => onChange({ ...extra, ...patch });
  const age = findFeature(feats, 'age_check');
  const serials = findFeature(feats, 'serials');
  const warranty = findFeature(feats, 'warranty');
  const ticket = findFeature(feats, 'service_ticket');
  const rental = findFeature(feats, 'rental');
  const measure = findFeature(feats, 'measurements');
  const delivery = findFeature(feats, 'delivery');
  const gift = findFeature(feats, 'gift_note');
  if (!age && !serials && !warranty && !ticket && !rental && !measure && !delivery && !gift) return null;
  const needsPhone = (extra.ticket || extra.rental) && !customer?.phone;
  return (
    <fieldset className="stack" style={{ border: '1px solid var(--border, #ddd)', borderRadius: 8, padding: '8px 10px', gap: 8 }}>
      <legend className="small"><strong>Details for this sale</strong></legend>
      {age && (
        <label className={s.inlineCheck}>
          <input type="checkbox" checked={extra.ageChecked} onChange={(e) => set({ ageChecked: e.target.checked })} />
          I checked ID: the customer is {age.minAge} or older
        </label>
      )}
      {serials && cart.filter((l) => !l.weighed).map((l) => (
        <label key={lineKey(l)} className="small">Serial or IMEI: {l.item.name}{l.quantity > 1 ? ` (${l.quantity}, separate with commas)` : ''}
          <input value={extra.serials[lineKey(l)] || ''} maxLength={400} placeholder="Optional"
            onChange={(e) => set({ serials: { ...extra.serials, [lineKey(l)]: e.target.value } })} />
        </label>
      ))}
      {warranty && (
        <label className={s.inlineCheck}>Warranty (months)
          <input type="number" min="0" max="240" step="1" style={{ width: 80 }} value={extra.warranty === '' ? String(warranty.months) : extra.warranty}
            onChange={(e) => set({ warranty: e.target.value })} />
        </label>
      )}
      {ticket && (
        <>
          <label className={s.inlineCheck}>
            <input type="checkbox" checked={extra.ticket} onChange={(e) => set({ ticket: e.target.checked, pickupOn: extra.pickupOn || addDays(ticket.days || 3) })} />
            Customer leaves it with us ({ticket.label.toLowerCase()} ticket)
          </label>
          {extra.ticket && (
            <>
              <label className="small">What needs doing<textarea rows={2} maxLength={1000} value={extra.ticketDetails} onChange={(e) => set({ ticketDetails: e.target.value })} /></label>
              <label className={s.inlineCheck}>Ready by<input type="date" value={extra.pickupOn} onChange={(e) => set({ pickupOn: e.target.value })} /></label>
            </>
          )}
        </>
      )}
      {rental && (
        <>
          <label className={s.inlineCheck}>
            <input type="checkbox" checked={extra.rental} onChange={(e) => set({ rental: e.target.checked, returnOn: extra.returnOn || addDays(rental.days || 1) })} />
            This is a rental
          </label>
          {extra.rental && <label className={s.inlineCheck}>Due back<input type="date" value={extra.returnOn} onChange={(e) => set({ returnOn: e.target.value })} /></label>}
        </>
      )}
      {measure && (measure.fields || []).length > 0 && (
        <details>
          <summary className="small">Measurements</summary>
          <div className="form-grid">
            {(measure.fields || []).map((f) => (
              <label key={f} className="small">{f}<input value={extra.measurements[f] || ''} maxLength={40}
                onChange={(e) => set({ measurements: { ...extra.measurements, [f]: e.target.value } })} /></label>
            ))}
          </div>
        </details>
      )}
      {delivery && (
        <>
          <label className={s.inlineCheck}><input type="checkbox" checked={extra.delivery} onChange={(e) => set({ delivery: e.target.checked })} />Deliver this order</label>
          {extra.delivery && (
            <>
              <label className={s.inlineCheck}>Delivery date<input type="date" value={extra.deliveryOn} onChange={(e) => set({ deliveryOn: e.target.value })} /></label>
              <label className="small">Address<textarea rows={2} maxLength={500} value={extra.deliveryAddress} onChange={(e) => set({ deliveryAddress: e.target.value })} /></label>
            </>
          )}
        </>
      )}
      {gift && <label className="small">Gift note on the receipt<textarea rows={2} maxLength={500} value={extra.giftNote} onChange={(e) => set({ giftNote: e.target.value })} /></label>}
      {(needsPhone || (!customer && (ticket || rental))) && (
        <label className="small">Customer mobile for updates{needsPhone ? '' : ' (optional)'}
          <input type="tel" value={extra.phone} maxLength={30} placeholder="+971 50 123 4567" onChange={(e) => set({ phone: e.target.value })} />
        </label>
      )}
    </fieldset>
  );
}
