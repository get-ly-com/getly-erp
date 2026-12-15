import { FormEvent, useEffect, useState, KeyboardEvent } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AccountingNav from '@/components/AccountingNav';
import { Amount, NameWithAvatar, PageHead, StatusPill, Facts, SortTh, rowOpener, useSort } from '@/components/AccountingKit';
import Drawer from '@/components/Drawer';
import Attachments from '@/components/Attachments';
import Link from 'next/link';
import { useRouter } from 'next/router';
import AppShell, { useAccount } from '@/components/AppShell';
import CurrencyFields from '@/components/CurrencyFields';
import EmptyState from '@/components/EmptyState';
import Segmented from '@/components/ui/Segmented';
import k from '@/styles/accounting.module.css';
import Modal from '@/components/Modal';
import PreparedNote from '@/components/PreparedNote';
import { SkeletonTable } from '@/components/Skeleton';
import { StockLinePicker, toEntryLine, useItemUnits, useStockItems } from '@/components/StockUnits';
import { TraceButton } from '@/components/TraceChain';
import { toast } from '@/components/Toast';
import { api, formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { usePrefill } from '@/lib/prefill';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';
import OpenPoAgeing from '@/components/OpenPoAgeing';

const blankLine = { description: '', account_id: '', quantity: '1', unit_price: '', tax_rate_id: '', cost_center_id: '' };
const blankOrder = { vendor_id: '', order_date: '', expected_date: '', notes: '', currency: '', exchange_rate: '1', line_items: [blankLine] };

// Opens the side panel on click, Enter or Space, so the row works without a mouse
const openable = (label: string, open: () => void) => ({
  ...rowOpener(open),
  tabIndex: 0,
  'aria-label': label,
  onKeyDown: (event: KeyboardEvent<HTMLTableRowElement>) => {
    if (event.target !== event.currentTarget || (event.key !== 'Enter' && event.key !== ' ')) return;
    event.preventDefault();
    open();
  }
});

export default function PurchaseOrders() {
  return <AppShell><OrdersApp /></AppShell>;
}

function OrdersApp() {
  const [open, setOpen] = useState<any | null>(null);
  const [orders, setOrders] = useState<any[]>([]);
  const [vendors, setVendors] = useState<any[]>([]);
  const [accounts, setAccounts] = useState<any[]>([]);
  const [taxRates, setTaxRates] = useState<any[]>([]);
  const [costCenters, setCostCenters] = useState<any[]>([]);
  const [role, setRole] = useState('');
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [form, setForm] = useState<any>(null);
  const [status, setStatus] = useState<string>('all');
  const [q, setQ] = useState('');
  const canEdit = useAccount()?.canEdit;
  const newOrder = () => setForm({ ...blankOrder, order_date: today() });
  // From the command palette: a filled-in order to check
  usePrefill('purchase_order', !loading && canEdit !== false, (fields) => setForm({ ...blankOrder, order_date: today(), ...fields, _prepared: true }));

  const load = async () => {
    try {
      const [orderRows, vendorRows, accountRows, rateRows, centerRows, me] = await Promise.all([
        api.get('/api/accounting/purchase-orders'),
        api.get('/api/accounting/vendors'),
        api.get('/api/accounting/accounts'),
        api.get('/api/accounting/tax-rates'),
        api.get('/api/accounting/cost-centers'),
        api.get('/api/me')
      ]);
      setOrders(orderRows);
      setVendors(vendorRows);
      setAccounts(accountRows.filter((account: any) =>
        ['expense', 'asset'].includes(account.type) && account.is_active && !account.is_cash && !['1200', '1300', '1590'].includes(account.code)));
      setTaxRates(rateRows);
      setCostCenters(centerRows);
      setRole(me.tenant.role);
      setError('');
    } catch (err: any) {
      setError(err.message);
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    load();
  }, []);

  // Links from comments and the bell (?open=<order id>) open that order's panel
  const router = useRouter();
  useEffect(() => {
    const wanted = router.query.open;
    if (typeof wanted !== 'string' || loading) return;
    const found = orders.find((order) => order.id === wanted);
    if (found) setOpen(found);
  }, [router.query.open, loading]);

  const { busy, run: once } = useSubmit();
  // One action at a time, so a double click cannot repeat it
  const run = (action: () => Promise<unknown>, title: string, detail?: string) => once(async () => {
    try {
      await action();
      await load();
      toast.success(title, { detail });
    } catch (err: any) {
      setError(err.message);
    }
  });

  const reject = (order: any) => {
    const note = window.prompt(`Why are you rejecting ${order.po_number}?`);
    if (note !== null) run(() => api.post(`/api/accounting/purchase-orders/${order.id}/decide`, { approve: false, note }), 'Order rejected', `${order.po_number} went back to whoever raised it`);
  };

  const remove = async (order: any) => {
    if ((await confirmDialog(`Delete ${order.po_number}? This can't be undone.`))) {
      run(() => api.delete(`/api/accounting/purchase-orders/${order.id}`), 'Order deleted', `${order.po_number} is gone`);
    }
  };

  const manager = ['owner', 'admin'].includes(role);
  const sc = (st: string) => st === 'all' ? orders.length : orders.filter((order) => order.status === st).length;
  const needle = q.trim().toLowerCase();
  const shown = orders.filter((order) => (status === 'all' || order.status === status)
    && (!needle || [order.po_number, order.vendor?.name, order.notes].some((v) => String(v || '').toLowerCase().includes(needle))));
  const orderSortValue = (order: any, key: string): any => {
    if (key === 'po_number') return order.po_number || '';
    if (key === 'vendor_name') return order.vendor?.name || '';
    if (key === 'order_date') return order.order_date || '';
    if (key === 'status') return order.status;
    if (key === 'amount') return Number(order.amount);
    return null;
  };
  const { sorted: shownSorted, sort: orderSort, toggle: toggleOrderSort } = useSort(shown, orderSortValue);

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Purchase orders" line="An order posts nothing to the books. Once approved it can become a draft bill. People can't approve their own order if someone else in the company can.">
        <button className="primary" onClick={newOrder}>New purchase order</button>
      </PageHead>

      <OpenPoAgeing />

      <Drawer open={!!open} title={open?.po_number || ''} subtitle={open?.vendor?.name} onClose={() => setOpen(null)}
        footer={open && <><Link className="button" href={`/dashboard/accounting/purchase-order/${open.id}`}>Print or save as PDF</Link> <Link className="button" href="/dashboard/accounting/bills">Go to bills</Link></>}>
        {open && (
          <>
          <Facts items={[['Vendor', open.vendor?.name || '—'], ['Order date', formatDate(open.order_date)], ['Expected', open.expected_date ? formatDate(open.expected_date) : '—'],
            ['Status', <StatusPill key="s" status={open.status} />], ['Amount', <Amount key="a" value={open.amount} currency={open.currency} />], ['Notes', open.notes || open.decision_note || '—']]} />
          <Attachments recordType="purchase_order" recordId={open.id} />
          </>
        )}
      </Drawer>
      {!loading && <p className="sr-only" role="status" aria-live="polite">{`${orders.length} ${orders.length === 1 ? 'purchase order' : 'purchase orders'}`}</p>}
      <ErrorNotice message={error} onRetry={() => { load(); }} />

      {!loading && ((manager && sc('pending') > 0) || sc('approved') > 0 || sc('rejected') > 0) && (
        <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {manager && sc('pending') > 0 && <li><b>{sc('pending')}</b> {sc('pending') === 1 ? 'order is' : 'orders are'} waiting for your approval. <button type="button" className="link" onClick={() => setStatus('pending')}>Review them</button></li>}
            {sc('approved') > 0 && <li><b>{sc('approved')}</b> approved {sc('approved') === 1 ? 'order hasn’t' : 'orders haven’t'} been turned into a bill yet. <button type="button" className="link" onClick={() => setStatus('approved')}>Show them</button></li>}
            {sc('rejected') > 0 && <li><b>{sc('rejected')}</b> {sc('rejected') === 1 ? 'order was' : 'orders were'} rejected. Edit and resend, or delete. <button type="button" className="link" onClick={() => setStatus('rejected')}>Show them</button></li>}
          </ul>
        </div>
      )}

      {loading ? <SkeletonTable rows={5} columns={6} /> : orders.length === 0 ? (
        <div className="card">
          <EmptyState icon="quote" title="No purchase orders yet" line="Raise an order before you buy, get it approved, then turn it into a bill in one click."
            action={canEdit ? { label: 'New purchase order', onClick: newOrder } : undefined} />
        </div>
      ) : (
        <div className="card table-wrap">
          <div className={k.listBar}>
            <label className={k.search}><span className="sr-only">Search purchase orders</span>
              <input type="search" placeholder="Search order number or vendor" value={q} onChange={(e) => setQ(e.target.value)} /></label>
            <Segmented label="Show orders" size="sm" value={status} onChange={setStatus} options={[
              { value: 'all', label: `All ${sc('all')}` }, { value: 'draft', label: `Draft ${sc('draft')}` }, { value: 'pending', label: `Waiting ${sc('pending')}` },
              { value: 'approved', label: `Approved ${sc('approved')}` }, { value: 'billed', label: `Billed ${sc('billed')}` }, { value: 'rejected', label: `Rejected ${sc('rejected')}` },
              ...(sc('cancelled') ? [{ value: 'cancelled', label: `Cancelled ${sc('cancelled')}` }] : [])]} />
          </div>
          {shown.length === 0 ? <EmptyState compact icon="search" title="No orders match" line="Try another search or status." action={{ label: 'Clear filters', onClick: () => { setQ(''); setStatus('all'); } }} /> : (
          <table className={k.collapse}>
            <thead>
              <tr>
                <SortTh sortKey="po_number" sort={orderSort} onSort={toggleOrderSort}>Order</SortTh>
                <SortTh sortKey="vendor_name" sort={orderSort} onSort={toggleOrderSort}>Vendor</SortTh>
                <SortTh sortKey="order_date" sort={orderSort} onSort={toggleOrderSort} className={k.lo}>Date</SortTh>
                <SortTh sortKey="status" sort={orderSort} onSort={toggleOrderSort}>Status</SortTh>
                <SortTh sortKey="amount" sort={orderSort} onSort={toggleOrderSort} numeric>Amount</SortTh>
                <th />
              </tr>
            </thead>
            <tbody>
              {shownSorted.map((order) => (
                <tr key={order.id} {...openable(`Open purchase order ${order.po_number}`, () => setOpen(order))}>
                  <td>{order.po_number}</td>
                  <td className="wrap">{order.vendor?.name && <NameWithAvatar name={order.vendor.name} />}{order.decision_note && <div className="muted">{order.decision_note}</div>}</td>
                  <td className={k.lo}>{formatDate(order.order_date)}</td>
                  <td><StatusPill status={order.status} label={order.status === 'pending' ? 'Waiting for approval' : undefined} /></td>
                  <td className="num"><Amount value={order.amount} currency={order.currency} /></td>
                  <td>
                    <div className="row-actions">
                      <TraceButton kind="po" id={order.id} label={order.po_number} />
                      {order.status === 'draft' && (
                        <button className="small" onClick={() => run(() => api.post(`/api/accounting/purchase-orders/${order.id}/submit`, {}), 'Sent for approval', `${order.po_number} is waiting for an owner or admin`)}>Send for approval</button>
                      )}
                      {order.status === 'pending' && manager && (
                        <>
                          <button className="small" onClick={() => run(() => api.post(`/api/accounting/purchase-orders/${order.id}/decide`, { approve: true }), 'Order approved', `${order.po_number} can now become a bill`)}>Approve</button>
                          <button className="small danger" onClick={() => reject(order)}>Reject</button>
                        </>
                      )}
                      {order.status === 'approved' && (
                        <button className="small" onClick={() => run(() => api.post(`/api/accounting/purchase-orders/${order.id}/bill`, {}), 'Draft bill created', `${order.po_number} is now a draft bill. Approve it under Bills.`)}>Create bill</button>
                      )}
                      {['draft', 'rejected'].includes(order.status) && (
                        <>
                          <button className="small" onClick={() => setForm({ ...order, expected_date: order.expected_date || '', notes: order.notes || '', line_items: (order.line_items || []).map(toEntryLine) })}>Edit</button>
                          <button className="small danger" onClick={() => remove(order)}>Delete</button>
                        </>
                      )}
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
          )}
        </div>
      )}

      {form && (
        <OrderForm
          initial={form}
          vendors={vendors}
          accounts={accounts}
          taxRates={taxRates}
          costCenters={costCenters}
          onClose={() => setForm(null)}
          onSaved={load}
        />
      )}
    </div>
  );
}

function OrderForm({ initial, vendors, accounts, taxRates, costCenters, onClose, onSaved }: { initial: any; vendors: any[]; accounts: any[]; taxRates: any[]; costCenters: any[]; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState<any>(initial);
  const [error, setError] = useState('');
  const set = (field: string, value: unknown) => setForm({ ...form, [field]: value });

  const setLine = (index: number, field: string, value: string) =>
    set('line_items', form.line_items.map((line: any, i: number) => (i === index ? { ...line, [field]: value } : line)));
  // Stock item and the unit it is bought in (case of 12 and so on); stock still arrives in base units
  const stockItems = useStockItems();
  const itemUnits = useItemUnits();
  const stockAccountId = accounts.find((account) => account.code === '1400')?.id;
  const setLineFields = (index: number, changes: any) =>
    set('line_items', form.line_items.map((line: any, i: number) => (i === index ? { ...line, ...changes } : line)));

  const net = (line: any) => Number(line.quantity || 0) * Number(line.unit_price || 0);
  const subtotal = form.line_items.reduce((sum: number, line: any) => sum + net(line), 0);
  const tax = form.line_items.reduce((sum: number, line: any) => {
    const rate = taxRates.find(({ id }) => id === line.tax_rate_id);
    return sum + Math.round(net(line) * Number(rate?.rate || 0)) / 100;
  }, 0);

  const { busy, run } = useSubmit();
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      const { id, vendor_id, order_date, expected_date, notes, currency, exchange_rate, line_items } = form;
      try {
        await api.post('/api/accounting/purchase-orders', { id, vendor_id, order_date, expected_date, notes, currency, exchange_rate, line_items });
        await onSaved();
        toast.success(id ? 'Order saved' : 'Order created', { detail: `${money(subtotal + tax, currency || undefined)} with ${vendors.find((vendor) => vendor.id === vendor_id)?.name || 'your vendor'}` });
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={form.id ? `Edit ${form.po_number}` : 'New purchase order'} onClose={onClose}>
      <form onSubmit={submit}>
        <PreparedNote show={Boolean(form._prepared)} note={form._notes?.join(' ')} />
        <div className="form-grid">
          <label>Vendor
            <select required value={form.vendor_id} onChange={(e) => set('vendor_id', e.target.value)}>
              <option value="">Choose a vendor</option>
              {vendors.filter((vendor) => vendor.is_active || vendor.id === form.vendor_id).map((vendor) => (
                <option key={vendor.id} value={vendor.id}>{vendor.name}</option>
              ))}
            </select>
          </label>
          <label>Order date<input required type="date" value={form.order_date} onChange={(e) => set('order_date', e.target.value)} /></label>
          <label>Expected<input type="date" value={form.expected_date} onChange={(e) => set('expected_date', e.target.value)} /></label>
          <CurrencyFields
            currency={form.currency}
            rate={form.exchange_rate}
            locked={false}
            onChange={(currency, exchange_rate) => setForm((current: any) => ({ ...current, currency, exchange_rate }))}
          />
        </div>
        <div className="lines">
          {form.line_items.map((line: any, index: number) => (
            <div key={index}>
            <div className="order-line">
              <input required aria-label="Description" placeholder="Description" value={line.description} onChange={(e) => setLine(index, 'description', e.target.value)} />
              <select required aria-label="Account" value={line.account_id} onChange={(e) => setLine(index, 'account_id', e.target.value)}>
                <option value="">Account</option>
                {accounts.map((account) => <option key={account.id} value={account.id}>{account.code} {account.name}</option>)}
              </select>
              <input required aria-label="Quantity" type="number" min="0.01" step="0.01" value={line.quantity} onChange={(e) => setLine(index, 'quantity', e.target.value)} />
              <input required aria-label="Unit price" placeholder="Price" type="number" min="0" step="0.01" value={line.unit_price} onChange={(e) => setLine(index, 'unit_price', e.target.value)} />
              <select aria-label="Tax" value={line.tax_rate_id || ''} onChange={(e) => setLine(index, 'tax_rate_id', e.target.value)}>
                <option value="">No tax</option>
                {taxRates.filter((rate) => rate.is_active || rate.id === line.tax_rate_id).map((rate) => <option key={rate.id} value={rate.id}>{rate.name}</option>)}
              </select>
              <select aria-label="Cost center" value={line.cost_center_id || ''} onChange={(e) => setLine(index, 'cost_center_id', e.target.value)}>
                <option value="">No center</option>
                {costCenters.filter((center) => center.is_active || center.id === line.cost_center_id).map((center) => <option key={center.id} value={center.id}>{center.code} {center.name}</option>)}
              </select>
              <button type="button" aria-label="Remove line" disabled={form.line_items.length === 1} onClick={() => set('line_items', form.line_items.filter((_: any, i: number) => i !== index))}>×</button>
            </div>
            <StockLinePicker line={line} items={stockItems} units={itemUnits} stockAccountId={stockAccountId} onChange={(changes) => setLineFields(index, changes)} />
            </div>
          ))}
        </div>
        <button type="button" onClick={() => set('line_items', [...form.line_items, blankLine])}>Add line</button>
        <p>Subtotal {money(subtotal, form.currency || undefined)} · Tax {money(tax, form.currency || undefined)} · Total: <strong>{money(subtotal + tax, form.currency || undefined)}</strong></p>
        <BudgetCheck form={form} />
        <label>Notes<textarea rows={2} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} className="primary">Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// Remaining budget for each fund and account on the order, before it is sent (public sector budget control).
// Shows only for lines whose cost center belongs to a fund.
function BudgetCheck({ form }: { form: any }) {
  const [check, setCheck] = useState<any | null>(null);
  const key = JSON.stringify([form.order_date, form.exchange_rate, form.line_items.map((l: any) => [l.account_id, l.cost_center_id, l.quantity, l.unit_price])]);
  useEffect(() => {
    const lines = form.line_items.filter((l: any) => l.account_id && l.cost_center_id);
    if (lines.length === 0) { setCheck(null); return; }
    const timer = setTimeout(() => {
      rpc('accounting', 'ps_po_budget_preview', { p_date: form.order_date || today(), p_lines: lines, p_order: form.id || null, p_rate: Number(form.exchange_rate) || 1 })
        .then(setCheck, () => setCheck(null));
    }, 400);
    return () => clearTimeout(timer);
  }, [key]);
  if (!check || check.lines.length === 0) return null;
  return (
    <div className="card" aria-live="polite">
      <strong>Budget left for {check.fiscal_year}</strong>
      <table>
        <thead><tr><th>Fund · account</th><th className="num">Left now</th><th className="num">This order</th><th className="num">Left after</th></tr></thead>
        <tbody>{check.lines.map((l: any) => (
          <tr key={l.fund + l.account}>
            <td>{l.fund} · {l.account}</td>
            <td className="num">{l.no_budget ? 'No budget' : money(l.available)}</td>
            <td className="num">{money(l.this_order)}</td>
            <td className="num">{l.no_budget ? '—' : <span className={l.over ? 'error' : ''}>{money(l.left_after)}</span>}</td>
          </tr>
        ))}</tbody>
      </table>
      {check.lines.some((l: any) => l.over || l.no_budget) && (
        <p className={check.control_on && (check.block_overspend || check.require_appropriation) ? 'error small' : 'muted small'}>
          {!check.control_on ? 'Budget control is off, so this order can still be sent.'
            : check.lines.some((l: any) => l.over) && check.block_overspend ? 'This order goes over budget and will be refused when sent for approval. Ask for a budget transfer first.'
            : check.lines.some((l: any) => l.no_budget) && check.require_appropriation ? 'There is no budget line for this fund and account, so the order will be refused.'
            : 'This order goes over budget. It will be allowed and recorded as an overspend.'}
        </p>
      )}
    </div>
  );
}
