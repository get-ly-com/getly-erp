import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import ShopNav, { StatusBadge, amount } from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { describeChecks, dueLabel, reasonText, SEVERITY, TYPE_LABEL } from '@/lib/orderChecks';
import s from '@/styles/shop.module.css';

// Orders to check: the order approval engine (core_automation, migrations 4600/4610) decides each new order
// for companies with an approval policy. Orders it did not approve land here, earliest due first. A member
// approves or rejects each one with a note through core.resolve_order_check (4620), which also writes the
// override to decision_audits. Reads go through core.order_checks / core.order_check (members only).
export default function OrderChecks() {
  return <AppShell><OrderChecksApp /></AppShell>;
}

type Filter = 'open' | 'resolved';

function OrderChecksApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [filter, setFilter] = useState<Filter>('open');
  const [items, setItems] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [openId, setOpenId] = useState<string | null>(null);

  const load = useCallback(async () => {
    try {
      setItems(await rpc('core', 'order_checks', { p_status: filter }));
      setError('');
    } catch (err: any) { setError(err.message); }
  }, [filter]);
  useEffect(() => { setItems(null); load(); }, [load]);

  const head = (
    <div className="page-head">
      <div>
        <h1>Orders to check</h1>
        <p className="muted">Orders your approval rules did not approve on their own. The one due soonest is at the top. Open one to see what was checked, then approve or reject it with a short note.</p>
      </div>
      <Link href="/dashboard/shop/orders" className="button">All orders</Link>
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Orders to check didn’t load" message={error} onRetry={load} /></div>;

  return (
    <div className="stack">
      <ShopNav />
      {head}
      <div className="tabs" role="tablist" aria-label="Show">
        {([['open', 'Waiting'], ['resolved', 'Done']] as [Filter, string][]).map(([key, label]) => (
          <button key={key} type="button" role="tab" aria-selected={filter === key} className={`always ${filter === key ? 'active' : ''}`} onClick={() => setFilter(key)}>{label}</button>
        ))}
      </div>
      <section className="card" aria-label={filter === 'open' ? 'Waiting' : 'Done'}>
        {!items ? <SkeletonTable rows={4} columns={6} /> : items.length === 0 ? (
          filter === 'open'
            ? <EmptyState compact icon="inbox" title="Nothing waiting" line="When an order breaks one of your approval rules, it shows here for someone to approve or reject." />
            : <EmptyState compact icon="inbox" title="Nothing done yet" line="Orders you approve or reject are kept here with the note you wrote." />
        ) : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>{filter === 'open' ? 'Due' : 'Outcome'}</th><th>Order</th><th>Customer</th><th className="num">Amount</th><th className={s.hidePhone}>Why it’s here</th><th>Severity</th><th /></tr></thead>
              <tbody>
                {items.map((it) => {
                  const due = dueLabel(it.due_at);
                  const sev = SEVERITY[it.severity] || [it.severity, ''];
                  return (
                    <tr key={it.id}>
                      <td className="wrap">
                        {filter === 'open'
                          ? <span className={due.late ? 'badge overdue' : 'muted small'}>{due.text}</span>
                          : <span className={`badge ${it.resolution === 'approved' ? 'approved' : 'rejected'}`}>{it.resolution === 'approved' ? 'Approved' : it.resolution === 'rejected' ? 'Rejected' : 'Closed'}</span>}
                      </td>
                      <td>{it.number != null ? `#${it.number}` : <span className="muted small">Order removed</span>}{it.order_status && <div><StatusBadge status={it.order_status} /></div>}</td>
                      <td className="wrap">{it.customer_name || <span className="muted">No name</span>}</td>
                      <td className="num">{it.total != null ? amount(it.total, it.currency) : '—'}</td>
                      <td className={`wrap small ${s.hidePhone}`}>{TYPE_LABEL[it.exception_type] || it.exception_type}<div className="muted">{reasonText(it.reason)}</div></td>
                      <td><span className={`badge ${sev[1]}`}>{sev[0]}</span></td>
                      <td className="row-actions"><button className={`small ${filter === 'open' && canEdit ? 'primary' : ''}`} onClick={() => setOpenId(it.id)}>{filter === 'open' && canEdit ? 'Check' : 'View'}</button></td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}
      </section>
      {openId && <CheckDetail id={openId} canEdit={canEdit} onClose={() => setOpenId(null)} onDone={() => { setOpenId(null); load(); }} />}
    </div>
  );
}

function CheckDetail({ id, canEdit, onClose, onDone }: { id: string; canEdit: boolean; onClose: () => void; onDone: () => void }) {
  const [detail, setDetail] = useState<any | null>(null);
  const [error, setError] = useState('');
  const [note, setNote] = useState('');
  const [formError, setFormError] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setDetail(await rpc('core', 'order_check', { p_id: id })); setError(''); } catch (err: any) { setError(err.message); }
  }, [id]);
  useEffect(() => { load(); }, [load]);

  const resolve = (resolution: 'approved' | 'rejected') => run(async () => {
    if (note.trim().length < 3) { setFormError('Add a short note saying why'); return; }
    setFormError('');
    try {
      await rpc('core', 'resolve_order_check', { p_id: id, p_resolution: resolution, p_note: note.trim() });
      toast.success(resolution === 'approved' ? 'Order approved' : 'Order rejected');
      onDone();
    } catch (err: any) { setFormError(err.message); }
  });

  const o = detail?.order;
  const item = detail?.item;
  const title = o ? `Order #${o.number}` : 'Order';
  if (error) return <Modal title={title} onClose={onClose}><ErrorNotice title="This order didn’t load" message={error} onRetry={load} /></Modal>;
  if (!detail) return <Modal title={title} onClose={onClose}><SkeletonTable rows={4} columns={2} /></Modal>;

  const open = !['resolved', 'cancelled'].includes(item.status);
  const checks = describeChecks(detail.decision?.checks, detail.decision?.rule_name);
  const due = dueLabel(item.due_at);

  return (
    <Modal title={title} onClose={onClose} wide>
      <div className="stack">
        <div>
          <p style={{ margin: 0 }}><strong>{o?.customer_name || 'No name'}</strong>{o?.email && <span className="muted"> · {o.email}</span>}</p>
          <p className="muted small" style={{ margin: '4px 0 0' }}>
            {o ? <>{amount(o.total, o.currency)} · {o.channel === 'pos' ? 'In store' : 'Online'} · placed {new Date(o.created_at).toLocaleString()}</> : 'This order has been removed from Orders.'}
          </p>
          <p style={{ margin: '8px 0 0' }}>
            <span className={`badge ${(SEVERITY[item.severity] || ['', ''])[1]}`}>{(SEVERITY[item.severity] || [item.severity])[0]}</span>{' '}
            <strong>{TYPE_LABEL[item.exception_type] || item.exception_type}.</strong> {reasonText(item.reason)}
            {open && <span className={due.late ? 'badge overdue' : 'muted small'} style={{ marginLeft: 8 }}>{due.text}</span>}
          </p>
        </div>

        <section aria-labelledby="oc-checks">
          <h3 id="oc-checks" className={s.title}>What was checked</h3>
          {checks.length === 0 ? <p className="muted small">The engine’s record for this order is missing.</p> : (
            <ul style={{ listStyle: 'none', padding: 0, margin: 0, display: 'grid', gap: 6 }}>
              {checks.map((c) => (
                <li key={c.key} style={{ display: 'flex', gap: 8, alignItems: 'baseline' }}>
                  <span className={`badge ${c.tone === 'ok' ? 'approved' : c.tone === 'bad' ? 'rejected' : 'pending'}`} style={{ minWidth: 70, justifyContent: 'center' }}>{c.tone === 'ok' ? 'Fine' : c.tone === 'bad' ? 'Problem' : 'Note'}</span>
                  <span><strong>{c.label}:</strong> {c.text}</span>
                </li>
              ))}
            </ul>
          )}
        </section>

        {detail.lines.length > 0 && (
          <section aria-labelledby="oc-lines">
            <h3 id="oc-lines" className={s.title}>Items</h3>
            <div className="table-wrap">
              <table>
                <thead><tr><th>Item</th><th className="num">Qty</th><th className="num">Price</th><th className="num">Total</th></tr></thead>
                <tbody>
                  {detail.lines.map((l: any, i: number) => (
                    <tr key={i}><td className="wrap">{l.name}{l.sku && <div className="muted small">{l.sku}</div>}</td><td className="num">{l.quantity}</td><td className="num">{amount(l.unit_price, o?.currency)}</td><td className="num">{amount(l.total, o?.currency)}</td></tr>
                  ))}
                </tbody>
              </table>
            </div>
          </section>
        )}

        {detail.history.length > 0 && (
          <section aria-labelledby="oc-history">
            <h3 id="oc-history" className={s.title}>Decision record</h3>
            <ul style={{ margin: 0, paddingLeft: 18 }}>
              {detail.history.map((h: any, i: number) => (
                <li key={i} className="small">
                  <strong>{h.to === 'approved' ? 'Approved' : h.to === 'rejected' ? 'Rejected' : h.to}</strong> by {h.by || 'someone'} on {new Date(h.at).toLocaleString()}: “{h.reason}”
                </li>
              ))}
            </ul>
          </section>
        )}

        {open && canEdit && (
          <section aria-labelledby="oc-decide">
            <h3 id="oc-decide" className={s.title}>Your decision</h3>
            <label className="field">
              <span>Note (saved with your decision)</span>
              <textarea rows={3} maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)} placeholder="For example: called the customer, order is genuine" aria-invalid={!!formError} />
            </label>
            {formError && <p className="error small" role="alert" style={{ margin: '6px 0 0' }}>{formError}</p>}
            <p className="muted small" style={{ margin: '6px 0 10px' }}>This records your decision. It doesn’t change the order itself: to cancel or refund it, use Orders.</p>
            <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
              <button className="primary" disabled={busy} onClick={() => resolve('approved')}>{busy ? 'Saving…' : 'Approve'}</button>
              <button className="danger" disabled={busy} onClick={() => resolve('rejected')}>Reject</button>
              <button disabled={busy} onClick={onClose}>Not now</button>
            </div>
          </section>
        )}
        {open && !canEdit && <p className="muted small">Your role can view this order but not approve or reject it.</p>}
        {!open && item.resolution_notes && !detail.history.length && (
          <p className="small">{item.resolution === 'approved' ? 'Approved' : 'Rejected'} by {item.resolved_by || 'someone'}: “{item.resolution_notes}”</p>
        )}
      </div>
    </Modal>
  );
}
