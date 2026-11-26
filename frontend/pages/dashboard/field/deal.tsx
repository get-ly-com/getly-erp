import { FormEvent, useEffect, useState } from 'react';
import Link from 'next/link';
import { useRouter } from 'next/router';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import FieldNav from '@/components/FieldNav';
import Stat from '@/components/ui/Stat';
import s from '@/styles/field.module.css';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { money, queryId } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { carName, km } from './dealer';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function DealSheet() {
  return <AppShell><DealApp /></AppShell>;
}

const num = (v: any) => (v === '' || v === null || v === undefined ? 0 : Number(v));

function DealApp() {
  const router = useRouter();
  const canEdit = !!useAccount()?.canEdit;
  const id = queryId(router.query.id);
  const vehicleParam = queryId(router.query.vehicle);
  const { busy, run } = useSubmit();
  const [deal, setDeal] = useState<any>(null);
  const [cars, setCars] = useState<any[] | null>(null);
  const [form, setForm] = useState<any>(null);
  const [hasTrade, setHasTrade] = useState(false);
  const [error, setError] = useState('');
  const [closing, setClosing] = useState(false);

  useEffect(() => {
    if (!router.isReady) return;
    (async () => {
      try {
        const overview = await rpc('field', 'dealer_overview', {});
        const d = id ? await rpc('field', 'dealer_deal', { p_id: id }) : null;
        const open = (overview.vehicles || []).filter((v: any) => v.status === 'in_stock' || (d && v.id === d.vehicle_id));
        setCars(open);
        setDeal(d);
        const start = d?.vehicle_id || vehicleParam || open[0]?.id || '';
        const car = open.find((v: any) => v.id === start);
        setHasTrade(!!d?.trade_in);
        setForm({
          vehicle_id: start, customer_name: d?.customer_name || '', customer_email: d?.customer_email || '', customer_phone: d?.customer_phone || '',
          sale_price: d?.sale_price ?? car?.asking_price ?? '', finance_amount: d && Number(d.finance_amount) ? d.finance_amount : '',
          finance_company: d?.finance_company || '', deposit: d && Number(d.deposit) ? d.deposit : '', notes: d?.notes || '',
          trade_in: d?.trade_in ? { ...d.trade_in, value: d.trade_in_value } : { vin: '', make: '', model: '', year: '', mileage: '', registration: '', value: '' },
          addons: (d?.addons || []).map((a: any) => ({ description: a.description, price: a.price, cost: a.cost }))
        });
        setError('');
      } catch (err: any) { setError(err.message); }
    })();
  }, [router.isReady, id]);

  if (!form || !cars) return <div className="stack"><FieldNav />{error ? <ErrorNotice title="Couldn’t open this deal" message={error} onRetry={() => router.reload()} /> : <SkeletonTable rows={6} columns={3} />}</div>;

  const set = (key: string, value: any) => setForm((f: any) => ({ ...f, [key]: value }));
  const setTrade = (key: string, value: any) => setForm((f: any) => ({ ...f, trade_in: { ...f.trade_in, [key]: value } }));
  const setAddon = (i: number, key: string, value: any) => setForm((f: any) => ({ ...f, addons: f.addons.map((a: any, n: number) => (n === i ? { ...a, [key]: value } : a)) }));
  const closed = deal && deal.status !== 'draft';
  const editable = canEdit && !closed;
  const car = cars.find((v) => v.id === form.vehicle_id) || deal?.vehicle;

  // Live sums while editing; the saved deal's figures come from the database
  const addons = form.addons.reduce((t: number, a: any) => t + num(a.price), 0);
  const addonCost = form.addons.reduce((t: number, a: any) => t + num(a.cost), 0);
  const trade = hasTrade ? num(form.trade_in.value) : 0;
  const total = num(form.sale_price) + addons;
  const owed = total - trade;
  const toPay = owed - num(form.finance_amount) - num(form.deposit);
  const cost = num(car?.total_cost ?? deal?.vehicle_cost);
  const profit = num(form.sale_price) - cost + addons - addonCost;

  const save = (e?: FormEvent) => {
    e?.preventDefault();
    return run(async () => {
      try {
        const saved = await rpc('field', 'dealer_save_deal', { p_id: deal?.id || null, p_data: { ...form, trade_in: hasTrade ? form.trade_in : null } });
        toast.success(deal ? 'Deal saved' : `Deal #${saved.number} started`, { detail: `${carName(saved.vehicle)} is now on hold for ${saved.customer_name}` });
        if (!deal) router.replace(`/dashboard/field/deal?id=${saved.id}`);
        else setDeal({ ...deal, ...saved });
        setError('');
      } catch (err: any) { setError(err.message); }
    });
  };

  const cancel = () => run(async () => {
    if (!(await confirmDialog('Cancel this deal? The car goes back on sale and the trade-in is dropped.'))) return;
    try { setDeal(await rpc('field', 'dealer_cancel_deal', { p_id: deal.id })); toast.success('Deal cancelled'); } catch (err: any) { setError(err.message); }
  });

  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div>
          <h1>{deal ? `Deal #${deal.number}` : 'New deal'}</h1>
          <p className="muted">{closed ? (deal.status === 'invoiced' ? `Invoiced as ${deal.invoice_number}.` : 'This deal was cancelled.') : 'Price, trade-in, finance and extras on one sheet. When the buyer agrees, turn it into an invoice.'}</p>
        </div>
        <Link href="/dashboard/field/dealer"><Icon name="chevron-left" size={14} /> Car sales</Link>
      </div>
      {cars.length === 0 && !deal && (
        <div className="card"><EmptyState icon="inventory" title="No cars in stock to sell" line="Add one on the Car sales page first." action={{ label: 'Go to car sales', href: '/dashboard/field/dealer' }} /></div>
      )}

      {form.vehicle_id && (
        <div className={s.tiles} aria-live="polite">
          <Stat label="Invoice total" value={<span className={s.num}>{money(owed)}</span>} note={hasTrade ? `After ${money(trade)} trade-in` : 'No trade-in'} />
          <Stat label="Buyer still to pay" value={<span className={s.num}>{money(toPay)}</span>} note={toPay < 0 ? 'Finance and deposit are more than the total' : 'After finance and deposit'} tone={toPay < 0 ? 'bad' : undefined} />
          <Stat label="Your profit" value={<span className={s.num}>{money(profit)}</span>} note={profit < 0 ? 'This deal loses money' : 'After reconditioning and extras'} tone={profit < 0 ? 'bad' : profit > 0 ? 'good' : undefined} />
        </div>
      )}
      {editable && (toPay < 0 || profit < 0) && (
        <div className={`${s.attention} ${s.attentionBad}`} role="alert">
          <Icon name="warn" size={16} />
          <span>
            <strong>Check the numbers before you save</strong>
            {[toPay < 0 ? 'Finance and deposit add up to more than the invoice total' : '', profit < 0 ? `You would lose ${money(-profit)} on this car` : ''].filter(Boolean).join(' · ')}
          </span>
        </div>
      )}

      <form onSubmit={save} className="stack">
        <div className="card stack">
          <h2>Car and buyer</h2>
          <div className="form-grid">
            <label style={{ gridColumn: '1 / -1' }}>Car
              <select required disabled={!editable} value={form.vehicle_id} onChange={(e) => {
                const next = cars.find((v) => v.id === e.target.value);
                setForm((f: any) => ({ ...f, vehicle_id: e.target.value, sale_price: f.sale_price || next?.asking_price || '' }));
              }}>
                {(closed ? [deal.vehicle] : cars).map((v: any) => <option key={v.id} value={v.id}>#{v.stock_number} {carName(v)} · {v.vin}</option>)}
              </select>
            </label>
            <label>Buyer's name<input required disabled={!editable} maxLength={200} value={form.customer_name} onChange={(e) => set('customer_name', e.target.value)} /></label>
            <label>Email<input type="email" disabled={!editable} maxLength={254} value={form.customer_email} onChange={(e) => set('customer_email', e.target.value)} /></label>
            <label>Phone<input disabled={!editable} maxLength={40} value={form.customer_phone} onChange={(e) => set('customer_phone', e.target.value)} /></label>
            <label>Sale price<input required type="number" min="0.01" step="0.01" inputMode="decimal" disabled={!editable} value={form.sale_price} onChange={(e) => set('sale_price', e.target.value)} /></label>
          </div>
          {car && <p className="muted">{km(car.mileage)}{car.asking_price != null ? ` · asking ${money(car.asking_price)}` : ''}{cost ? ` · cost to you ${money(cost)}` : ''}</p>}
        </div>

        <div className="card stack">
          <label className="check"><input type="checkbox" disabled={!editable} checked={hasTrade} onChange={(e) => setHasTrade(e.target.checked)} /> <strong>The buyer is trading in a car</strong></label>
          {hasTrade && (
            <div className="form-grid">
              <label style={{ gridColumn: '1 / -1' }}>Trade-in VIN<input required disabled={!editable} minLength={11} maxLength={20} style={{ fontFamily: 'monospace' }} value={form.trade_in.vin} onChange={(e) => setTrade('vin', e.target.value.toUpperCase())} /></label>
              <label>Make<input required disabled={!editable} maxLength={60} value={form.trade_in.make} onChange={(e) => setTrade('make', e.target.value)} /></label>
              <label>Model<input required disabled={!editable} maxLength={60} value={form.trade_in.model} onChange={(e) => setTrade('model', e.target.value)} /></label>
              <label>Year<input type="number" disabled={!editable} min={1900} max={2100} value={form.trade_in.year || ''} onChange={(e) => setTrade('year', e.target.value)} /></label>
              <label>Mileage (km)<input type="number" disabled={!editable} min={0} value={form.trade_in.mileage ?? ''} onChange={(e) => setTrade('mileage', e.target.value)} /></label>
              <label>Number plate<input disabled={!editable} maxLength={20} value={form.trade_in.registration || ''} onChange={(e) => setTrade('registration', e.target.value)} /></label>
              <label>Value you're giving<input required type="number" min="0.01" step="0.01" inputMode="decimal" disabled={!editable} value={form.trade_in.value} onChange={(e) => setTrade('value', e.target.value)} /></label>
            </div>
          )}
          {hasTrade && <p className="muted">The trade-in comes off the invoice and goes into your stock at this value once the deal is invoiced.</p>}
        </div>

        <div className="card stack">
          <h2>Extras</h2>
          {form.addons.map((a: any, i: number) => (
            <div key={i} className="form-grid">
              <label>Extra<input required disabled={!editable} maxLength={300} value={a.description} onChange={(e) => setAddon(i, 'description', e.target.value)} placeholder="Extended warranty" /></label>
              <label>Price to buyer<input required type="number" min="0" step="0.01" inputMode="decimal" disabled={!editable} value={a.price} onChange={(e) => setAddon(i, 'price', e.target.value)} /></label>
              <label>Your cost<input type="number" min="0" step="0.01" inputMode="decimal" disabled={!editable} value={a.cost} onChange={(e) => setAddon(i, 'cost', e.target.value)} /></label>
              {editable && <div style={{ alignSelf: 'end' }}><button type="button" className="small" aria-label={`Remove extra ${a.description || i + 1}`} onClick={() => set('addons', form.addons.filter((_: any, n: number) => n !== i))}>Remove</button></div>}
            </div>
          ))}
          {editable && <div><button type="button" className="small" onClick={() => set('addons', [...form.addons, { description: '', price: '', cost: '' }])}><Icon name="plus" size={14} /> Add an extra</button></div>}
        </div>

        <div className="card stack">
          <h2>Paying for it</h2>
          <div className="form-grid">
            <label>Finance amount<input type="number" min="0" step="0.01" inputMode="decimal" disabled={!editable} value={form.finance_amount} onChange={(e) => set('finance_amount', e.target.value)} placeholder="None" /></label>
            <label>Finance company<input disabled={!editable} maxLength={120} value={form.finance_company} onChange={(e) => set('finance_company', e.target.value)} /></label>
            <label>Deposit taken<input type="number" min="0" step="0.01" inputMode="decimal" disabled={!editable} value={form.deposit} onChange={(e) => set('deposit', e.target.value)} placeholder="None" /></label>
          </div>
          <label>Notes<textarea rows={2} disabled={!editable} maxLength={2000} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
        </div>

        <div className="card stack">
          <h2>Deal sheet</h2>
          <div className="table-wrap"><table>
            <tbody>
              <tr><td>Car</td><td className="num">{money(num(form.sale_price))}</td></tr>
              {form.addons.filter((a: any) => a.description).map((a: any, i: number) => <tr key={i}><td>{a.description}</td><td className="num">{money(num(a.price))}</td></tr>)}
              {hasTrade && <tr><td>Less trade-in</td><td className="num">−{money(trade)}</td></tr>}
              <tr style={{ fontWeight: 600 }}><td>Invoice total</td><td className="num">{money(owed)}</td></tr>
              {num(form.finance_amount) > 0 && <tr><td>Paid by finance{form.finance_company ? ` (${form.finance_company})` : ''}</td><td className="num">−{money(num(form.finance_amount))}</td></tr>}
              {num(form.deposit) > 0 && <tr><td>Deposit</td><td className="num">−{money(num(form.deposit))}</td></tr>}
              <tr style={{ fontWeight: 600 }}><td>Buyer still to pay</td><td style={{ textAlign: 'right', color: toPay < 0 ? 'var(--danger)' : undefined }}>{money(toPay)}</td></tr>
              <tr className="muted"><td>Your profit on this car (after reconditioning and extras' cost)</td><td style={{ textAlign: 'right', color: profit < 0 ? 'var(--danger)' : undefined }}>{money(profit)}</td></tr>
            </tbody>
          </table></div>
          <ErrorNotice message={error} />
          <div className="form-actions">
            {editable && <button disabled={busy || !form.vehicle_id} aria-busy={busy} className={deal ? '' : 'primary'}>{busy ? 'Saving…' : deal ? 'Save changes' : 'Save deal and hold the car'}</button>}
            {editable && deal && <button type="button" className="primary" disabled={busy} onClick={() => setClosing(true)}>Create the invoice</button>}
            {editable && deal && <button type="button" className="ghost danger" disabled={busy} onClick={cancel}>Cancel deal</button>}
            {deal?.invoice_id && <Link className="button" href={`/dashboard/accounting/invoice/${deal.invoice_id}`}>Open invoice {deal.invoice_number}</Link>}
            <button type="button" onClick={() => window.print()}>Print</button>
          </div>
        </div>
      </form>

      {closing && deal && <CloseDeal deal={deal} onClose={() => setClosing(false)} onDone={(d) => { setClosing(false); setDeal(d); }} />}
    </div>
  );
}

function CloseDeal({ deal, onClose, onDone }: { deal: any; onClose: () => void; onDone: (d: any) => void }) {
  const { busy, run } = useSubmit();
  const [error, setError] = useState('');
  const [account, setAccount] = useState(deal.cash_accounts?.[0]?.id || '');
  const [ok, setOk] = useState(false);
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const d = await rpc('field', 'dealer_invoice_deal', { p_id: deal.id, p_confirm: ok, p_deposit_account: Number(deal.deposit) > 0 ? account : null });
        toast.success(`Invoice ${d.invoice_number} created`, { detail: `${carName(d.vehicle)} is sold` });
        onDone(d);
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={`Invoice deal #${deal.number}`} onClose={onClose}>
      <form onSubmit={submit} className="stack">
        <p>This sends an invoice for <strong>{money(deal.invoice_total)}</strong> to {deal.customer_name} and marks {carName(deal.vehicle)} as sold.
          {Number(deal.deposit) > 0 && <> The {money(deal.deposit)} deposit is recorded against it.</>}
          {deal.trade_in && <> The trade-in ({carName(deal.trade_in)}) goes into stock at {money(deal.trade_in_value)}.</>}
          {Number(deal.finance_amount) > 0 && <> Record the {money(deal.finance_amount)} from {deal.finance_company || 'the finance company'} as a payment on the invoice when it arrives.</>}
        </p>
        <p className="muted">Save the deal first if you changed anything. This can't be undone here; to reverse it, void the invoice in Accounting.</p>
        {Number(deal.deposit) > 0 && (
          <label>Deposit went into<select required value={account} onChange={(e) => setAccount(e.target.value)}>
            {(deal.cash_accounts || []).map((a: any) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}
          </select></label>
        )}
        <label className="check"><input type="checkbox" checked={ok} onChange={(e) => setOk(e.target.checked)} /> The buyer has agreed and I want to invoice now</label>
        <ErrorNotice message={error} />
        <div className="form-actions"><button disabled={busy || !ok} aria-busy={busy} className="primary">{busy ? 'Creating…' : 'Create invoice'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
