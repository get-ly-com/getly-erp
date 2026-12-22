import { useEffect, useState, KeyboardEvent } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AccountingNav from '@/components/AccountingNav';
import { Amount, NameWithAvatar, PageHead, StatusPill, Facts, SortTh, rowOpener, useSort } from '@/components/AccountingKit';
import Drawer from '@/components/Drawer';
import Attachments from '@/components/Attachments';
import Link from 'next/link';
import { useRouter } from 'next/router';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Segmented from '@/components/ui/Segmented';
import k from '@/styles/accounting.module.css';
import OrderForm from '@/components/purchasing/OrderForm';
import OrderPanel, { loadApproval } from '@/components/purchasing/OrderPanel';
import SupplierEmail from '@/components/purchasing/SupplierEmail';
import SignatureModal from '@/components/SignatureModal';
import { SkeletonTable } from '@/components/Skeleton';
import { toEntryLine } from '@/components/StockUnits';
import { TraceButton } from '@/components/TraceChain';
import { toast } from '@/components/Toast';
import { api, formatDate, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { usePrefill } from '@/lib/prefill';
import { blankLine, isMissingFunction, loadOrderOptions, toFormLine, type OrderOptions } from '@/lib/purchaseOrder';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';
import OpenPoAgeing from '@/components/OpenPoAgeing';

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
  const [options, setOptions] = useState<OrderOptions | null>(null);
  const [signing, setSigning] = useState<any | null>(null);
  const [emailing, setEmailing] = useState<any | null>(null);
  const [status, setStatus] = useState<string>('all');
  const [q, setQ] = useState('');
  const canEdit = useAccount()?.canEdit;
  const newOrder = () => setForm({ ...blankOrder, order_date: today() });
  // From the command palette: a filled-in order to check
  usePrefill('purchase_order', !loading && canEdit !== false, (fields) => setForm({ ...blankOrder, order_date: today(), ...fields, _prepared: true }));

  const load = async () => {
    try {
      const [orderRows, vendorRows, accountRows, rateRows, centerRows, me, orderOptions] = await Promise.all([
        api.get('/api/accounting/purchase-orders'),
        api.get('/api/accounting/vendors'),
        api.get('/api/accounting/accounts'),
        api.get('/api/accounting/tax-rates'),
        api.get('/api/accounting/cost-centers'),
        api.get('/api/me'),
        loadOrderOptions()
      ]);
      setOrders(orderRows);
      setOptions(orderOptions);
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

  const decide = async (order: any, name?: string, signature?: string) => {
    const res = await rpc<{ status: string; need: string | null }>('accounting', 'decide_purchase_order_signed', {
      p_order: order.id, p_approve: true, p_note: null, p_name: name || null, p_signature: signature || null
    });
    await load();
    if (res.status === 'approved') toast.success('Order approved', { detail: `${order.po_number} can now go to the supplier or become a bill` });
    else toast.success('Your approval is saved', { detail: `${order.po_number} still needs ${res.need === 'owner' ? 'the owner' : 'a second owner or admin'} to approve it` });
  };

  // The order's limit says who approves it and whether they sign (migration 9161)
  const approve = (order: any) => once(async () => {
    try {
      const state = await loadApproval(order.id).catch((err) => { if (isMissingFunction(err)) return null; throw err; });
      if (!state) {
        await api.post(`/api/accounting/purchase-orders/${order.id}/decide`, { approve: true });
        await load();
        toast.success('Order approved', { detail: `${order.po_number} can now become a bill` });
      } else if (state.block) toast.error(`${order.po_number} can’t be approved by you`, { detail: `${state.block}.` });
      else if (state.needs_signature) setSigning(order);
      else await decide(order);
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
    && (!needle || [order.po_number, order.vendor?.name, order.notes, ...(order.tags || [])].some((v) => String(v || '').toLowerCase().includes(needle))));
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
        footer={open && <>{canEdit && options && ['approved', 'billed'].includes(open.status) && <button type="button" className="primary" onClick={() => setEmailing(open)}>Email supplier</button>} <Link className="button" href={`/dashboard/accounting/purchase-order/${open.id}`}>Print or save as PDF</Link> <Link className="button" href="/dashboard/accounting/bills">Go to bills</Link></>}>
        {open && (
          <>
          <Facts items={[['Vendor', open.vendor?.name || '—'], ['Order date', formatDate(open.order_date)], ['Expected', open.expected_date ? formatDate(open.expected_date) : '—'],
            ['Status', <StatusPill key="s" status={open.status} />], ['Amount', <Amount key="a" value={open.amount} currency={open.currency} />], ['Notes', open.notes || open.decision_note || '—']]} />
          <OrderPanel order={open} />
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
              <input type="search" placeholder="Search order number, vendor or tag" value={q} onChange={(e) => setQ(e.target.value)} /></label>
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
                          <button className="small" disabled={busy} onClick={() => approve(order)}>Approve</button>
                          <button className="small danger" onClick={() => reject(order)}>Reject</button>
                        </>
                      )}
                      {order.status === 'approved' && (
                        <button className="small" onClick={() => run(() => api.post(`/api/accounting/purchase-orders/${order.id}/bill`, {}), 'Draft bill created', `${order.po_number} is now a draft bill. Approve it under Bills.`)}>Create bill</button>
                      )}
                      {['draft', 'rejected'].includes(order.status) && (
                        <>
                          <button className="small" onClick={() => setForm({ ...order, expected_date: order.expected_date || '', notes: order.notes || '', line_items: (order.line_items || []).map(toEntryLine).map(toFormLine) })}>Edit</button>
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
          options={options}
          onClose={() => setForm(null)}
          onSaved={load}
        />
      )}
      {signing && <SignatureModal title={`Approve ${signing.po_number}`} action="Sign and approve" onClose={() => setSigning(null)}
        line={`${signing.vendor?.name || 'Vendor'}. Your name and signature are kept with the order.`}
        onSign={async (name, signature) => { await decide(signing, name, signature); setSigning(null); }} />}
      {emailing && <SupplierEmail kind="purchase_order" refId={emailing.id} title={`Email ${emailing.po_number}`} onClose={() => setEmailing(null)} />}
    </div>
  );
}
