import Link from 'next/link';
import { useRouter } from 'next/router';
import { CSSProperties, FormEvent, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonStats } from '@/components/Skeleton';
import {
  CancelForm, ChangePlanForm, EditSubscriptionForm, InvoiceStatus, PauseForm, REASONS, RUNNING, SubscriptionStatus, UsageForm, every, schedule
} from '@/components/SubscriptionForms';
import SubscriptionsNav from '@/components/SubscriptionsNav';
import SubscriptionAutopay from '@/components/SubscriptionAutopay';
import SubscriptionCredit from '@/components/SubscriptionCredit';
import SubscriptionPlanning from '@/components/SubscriptionPlanning';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { useSort, SortTh } from '@/components/AccountingKit';
import { formatDate, money, queryId, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/subscriptions.module.css';

export default function SubscriptionPage() {
  return <AppShell><SubscriptionApp /></AppShell>;
}

const EVENTS: Record<string, [string, string]> = {
  created: ['Subscription started', 'good'],
  trial_started: ['Free trial started', 'info'],
  trial_converted: ['Trial converted to paid', 'good'],
  paused: ['Paused', 'warn'],
  resumed: ['Resumed', 'good'],
  cancel_scheduled: ['Set to cancel at period end', 'warn'],
  cancel_undone: ['Cancellation undone', 'good'],
  cancelled: ['Cancelled', 'bad'],
  expired: ['Ended on its end date', 'bad'],
  reactivated: ['Brought back', 'good'],
  upgraded: ['Upgraded', 'good'],
  downgraded: ['Downgraded', 'warn'],
  changed: ['Plans changed', 'info'],
  invoiced: ['Invoiced', 'info'],
  usage_billed: ['Usage billed early', 'info'],
  prepaid_added: ['Prepaid units added', 'info'],
  details_changed: ['Billing details changed', 'info'],
  change_planned: ['Change planned', 'info'],
  bank_debit_sent: ['Bank debit sent', 'info'],
  usage_threshold: ['Early usage billing set', 'info'],
  past_due: ['Marked past due', 'bad'],
  recovered: ['Paid up again', 'good'],
  coupon_applied: ['Coupon added', 'good'],
  coupon_removed: ['Coupon removed', 'warn']
};

const SECTION_STYLE: CSSProperties = { display: 'grid', gap: 12 };
const TITLE_STYLE: CSSProperties = { margin: 0, fontSize: 'var(--text-md)' };

const ACTOR: Record<string, string> = { team: 'by your team', customer: 'by the customer', billing: 'automatically' };

const humanize = (kind: string) => kind.charAt(0).toUpperCase() + kind.slice(1).replace(/_/g, ' ');

function eventLine(event: any, currency: string) {
  const d = event.detail || {};
  if (d.reason) return `${REASONS[d.reason] || d.reason}${d.note ? `: “${d.note}”` : ''}`;
  if (d.note) return d.note;
  if (d.code) return d.name ? `${d.code} · ${d.name}` : d.code;
  if (Number(d.discount) > 0) return `${money(d.discount, currency)} discount${d.invoice_number ? ` · invoice ${d.invoice_number}` : ''}`;
  if (event.kind === 'trial_started' && d.trial_days) return `${d.trial_days} days`;
  if (d.ends_on) return `Ends ${formatDate(d.ends_on)}`;
  if (d.next_billing_date) return `Next bill ${formatDate(d.next_billing_date)}`;
  if (d.old_amount !== undefined && d.new_amount !== undefined) {
    return `${money(d.old_amount, currency)} → ${money(d.new_amount, currency)} per period${d.invoice_number ? ` · invoice ${d.invoice_number}` : ''}`;
  }
  return '';
}

function SubscriptionApp() {
  const router = useRouter();
  const subId = queryId(router.query.id);
  const canEdit = useAccount()?.canEdit;
  const [detail, setDetail] = useState<any>(null);
  const [error, setError] = useState('');
  const [open, setOpen] = useState<'' | 'edit' | 'change' | 'cancel' | 'pause' | 'usage' | 'coupon'>('');
  const [coupon, setCoupon] = useState<any>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    if (!subId) return;
    try {
      const [d, c] = await Promise.all([
        rpc('billing', 'subscription_detail', { p_sub: subId }),
        rpc('billing', 'subscription_coupon', { p_sub: subId }).catch(() => null)
      ]);
      setDetail(d);
      setCoupon(c);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, [subId]);

  const invoiceSort = useSort<any>(detail?.invoices || [], (row, key) => (key === 'amount' || key === 'balance' ? Number(row[key] || 0) : row[key]));

  if (!detail) {
    return (
      <div className="stack">
        <SubscriptionsNav />
        {error ? (
          <><ErrorNotice title="Could not open this subscription" message={error} onRetry={load} /><Link href="/dashboard/subscriptions/list">Back to subscriptions</Link></>
        ) : <div role="status" aria-label="Loading subscription"><SkeletonStats count={4} /></div>}
      </div>
    );
  }

  const sub = detail.subscription;
  const invoices: any[] = detail.invoices || [];
  const events: any[] = (detail.events || []).slice().reverse();
  const addons: any[] = detail.addons || [];
  const usage: any[] = detail.usage || [];
  const cur = sub.currency;
  const running = RUNNING.includes(sub.status);
  const ended = ['cancelled', 'expired'].includes(sub.status);
  const owed = invoices.filter((row) => ['sent', 'partial'].includes(row.status)).reduce((sum, row) => sum + Number(row.balance || 0), 0);
  const unbilled = addons.reduce((sum, row) => sum + Number(row.unbilled || 0) * Number(row.price || 0), 0);
  const isDue = running && sub.next_billing_date <= today();
  const discount = coupon?.active;
  const mrrAfter = Number(coupon?.mrr_after_discount ?? sub.mrr);

  const removeCoupon = async () => {
    if (!(await confirmDialog(`Remove the coupon from ${sub.customer_name}'s subscription? Bills go back to the full price from the next one.`, { confirmLabel: 'Remove coupon' }))) return;
    removeCouponNow();
  };
  const removeCouponNow = () => run(async () => {
    try {
      await rpc('billing', 'remove_coupon', { p_sub: sub.id });
      toast.success('Coupon removed', { detail: 'Bills go back to the full price from the next one.' });
      await load();
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    }
  });

  const act = (name: string, title: string, detailText: string) => run(async () => {
    try {
      await rpc('billing', name, { p_sub: sub.id });
      toast.success(title, { detail: detailText });
      await load();
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    }
  });

  const copyBilling = () => run(async () => {
    try {
      const token = await rpc<string>('billing', 'portal_link', { p_sub: sub.id });
      await navigator.clipboard?.writeText(`${window.location.origin}/billing/${token}`);
      toast.success('Billing page link copied', { detail: `${sub.customer_name} can manage or cancel their subscription there.` });
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    }
  });

  const copyPay = (token: string) => {
    navigator.clipboard?.writeText(`${window.location.origin}/pay/${token}`)
      .then(() => toast.success('Pay link copied', { detail: `Paste it into a message to ${sub.customer_name}.` }))
      .catch(() => toast.error('Could not copy the link'));
  };

  return (
    <div className="stack">
      <SubscriptionsNav />
      <header className={s.hero}>
        <div className={s.heroTop}>
          <div style={{ minWidth: 0 }}>
            <div className={s.crumbs}><Link href="/dashboard/subscriptions/list">Subscriptions</Link><Icon name="chevron-right" size={12} /><span>{sub.number}</span></div>
            <h1 className={s.heroTitle}>{sub.customer_name}</h1>
            <div className={s.facts}>
              <span><Icon name="scheduler" size={14} />{schedule(sub.interval_unit, sub.interval_count)} since <strong>{formatDate(sub.start_date)}</strong></span>
              {sub.customer_email && <span><Icon name="contact" size={14} />{sub.customer_email}</span>}
              <span><Icon name="invoice" size={14} />{sub.pay_link === 'online' ? 'Pays online' : 'Pays by invoice'} · {sub.due_days} day terms</span>
              {sub.end_date && <span><Icon name="clock" size={14} />{sub.auto_renew ? 'Renews after' : 'Ends'} {formatDate(sub.end_date)}</span>}
            </div>
          </div>
          <div className={s.heroActions}>
            <SubscriptionStatus sub={sub} />
            {canEdit && (
              <>
                {running && !sub.cancel_at_period_end && <button onClick={() => setOpen('change')}><Icon name="arrow-up-right" size={15} /> Change plans</button>}
                {running && <button onClick={() => setOpen('pause')}>Pause</button>}
                {!ended && <button disabled={busy} onClick={copyBilling}>Copy billing page link</button>}
                {sub.status === 'paused' && <button className="primary" disabled={busy} onClick={() => act('resume_subscription', 'Subscription resumed', `${sub.customer_name} is billed again from the next billing date.`)}>Resume</button>}
                {sub.cancel_at_period_end && running && <button className="primary" disabled={busy} onClick={() => act('reactivate_subscription', 'Cancellation undone', `${sub.customer_name} keeps renewing as before.`)}>Keep subscription</button>}
                {ended && <button className="primary" disabled={busy} onClick={() => act('reactivate_subscription', 'Subscription brought back', `${sub.customer_name} is active again and billed from today.`)}>Reactivate</button>}
                {!ended && <button onClick={() => setOpen('edit')}><Icon name="settings" size={15} /> Edit</button>}
                {!ended && !sub.cancel_at_period_end && <button className="danger" onClick={() => setOpen('cancel')}>Cancel</button>}
              </>
            )}
          </div>
        </div>
        {sub.cancel_at_period_end && running && (
          <div className={`${s.banner} ${s.bannerWarn}`}>
            <p><Icon name="warn" size={18} /><span>Ends on <strong>{formatDate(sub.next_billing_date)}</strong>{sub.churn_reason ? ` · ${REASONS[sub.churn_reason] || sub.churn_reason}` : ''}. No more invoices after that.</span></p>
          </div>
        )}
        {(() => {
          const late = (invoices || []).filter((row) => Number(row.balance) > 0 && row.due_date && row.due_date < today());
          return late.length > 0 && (
            <div className={`${s.banner} ${s.bannerWarn}`} role="note">
              <p><Icon name="warn" size={18} /><span><strong>{money(late.reduce((sum, row) => sum + Number(row.balance), 0), sub.currency)} is overdue</strong> on {late.length} {late.length === 1 ? 'invoice' : 'invoices'}. Send a reminder or a pay link from the invoice.</span></p>
            </div>
          );
        })()}
        {ended && (
          <div className={s.banner}>
            <p><Icon name="info" size={18} /><span>{sub.status === 'expired' ? 'Reached its end date' : 'Cancelled'} on <strong>{formatDate(sub.ended_at)}</strong>{sub.churn_reason ? ` · ${REASONS[sub.churn_reason] || sub.churn_reason}` : ''}{sub.churn_note ? `: “${sub.churn_note}”` : ''}</span></p>
          </div>
        )}
      </header>

      <div className={s.tiles}>
        <div className={s.tile}>
          <span className={s.tileLabel}>Each {every(sub.interval_unit, sub.interval_count)}</span>
          <span className={s.tileValue}>{money(sub.period_amount, cur)}</span>
          <span className={s.tileNote}>{Number(sub.mrr) ? `${money(sub.mrr)} a month in recurring revenue${discount && mrrAfter < Number(sub.mrr) ? ` · ${money(mrrAfter)} after the discount` : ''}` : 'Not counted in MRR right now'}</span>
        </div>
        <div className={`${s.tile} ${isDue ? s.tileWarn : ''}`}>
          <span className={s.tileLabel}>Next bill</span>
          <span className={s.tileValue}>{ended ? '—' : sub.status === 'paused' ? 'On hold' : isDue ? 'Due now' : formatDate(sub.next_billing_date)}</span>
          <span className={s.tileNote}>
            {sub.status === 'trial' && sub.trial_end ? `Free trial until ${formatDate(sub.trial_end)}` : isDue ? `Was due ${formatDate(sub.next_billing_date)}. Bill due subscriptions to invoice it.` : sub.current_period_start ? `Current period from ${formatDate(sub.current_period_start)}` : 'Not billed yet'}
          </span>
        </div>
        <div className={`${s.tile} ${owed > 0 ? s.tileWarn : ''}`}>
          <span className={s.tileLabel}>Owed</span>
          <span className={s.tileValue}>{money(owed, cur)}</span>
          <span className={s.tileNote}>{invoices.length} invoice{invoices.length === 1 ? '' : 's'} so far</span>
        </div>
        <div className={s.tile}>
          <span className={s.tileLabel}>Credit and extras</span>
          <span className={s.tileValue}>{money(sub.credit_balance, cur)}</span>
          <span className={s.tileNote}>Credit off the next bill{unbilled > 0 ? ` · ${money(unbilled, cur)} usage to bill` : ''}</span>
        </div>
      </div>

      <div className={s.grid2}>
        <div className="stack">
          <section className="card" aria-labelledby="plans-title" style={SECTION_STYLE}>
            <div className={s.panelHead}>
              <h2 id="plans-title" style={TITLE_STYLE}>Plans</h2>
              {canEdit && running && !sub.cancel_at_period_end && <button type="button" className="small ghost" onClick={() => setOpen('change')}>Change</button>}
            </div>
            <div className="table-wrap">
              <table>
                <thead><tr><th>Plan</th><th className="num">Qty</th><th className="num">Price</th><th className="num">Total</th></tr></thead>
                <tbody>
                  {(sub.lines || []).map((line: any) => (
                    <tr key={line.id}>
                      <td className="wrap">{line.name}{Number(line.setup_fee) > 0 && <div className={s.sub}>Setup fee {money(line.setup_fee, cur)}</div>}</td>
                      <td className="num">{line.quantity}</td>
                      <td className="num">{money(line.unit_price, cur)}</td>
                      <td className="num">{money(Number(line.unit_price) * Number(line.quantity), cur)}</td>
                    </tr>
                  ))}
                  <tr><td colSpan={3}><strong>Each {every(sub.interval_unit, sub.interval_count)}</strong></td><td className="num"><strong>{money(sub.period_amount, cur)}</strong></td></tr>
                  {discount && Number(discount.next_bill_discount) > 0 && (
                    <tr><td colSpan={3}>Discount on the next bill ({discount.code})</td><td className="num">−{money(discount.next_bill_discount, cur)}</td></tr>
                  )}
                </tbody>
              </table>
            </div>
            <div className={s.panelHead}>
              {discount ? (
                <span className="chip"><Icon name="money" size={14} /> {discount.code}: {discount.label} · {discount.remaining == null ? 'every bill' : `${discount.remaining} bill${discount.remaining === 1 ? '' : 's'} left`}{discount.periods_applied > 0 ? ` · used on ${discount.periods_applied} so far` : ''}</span>
              ) : <span className="muted small">No coupon on this subscription.</span>}
              {canEdit && !ended && (
                <span style={{ display: 'flex', gap: 8 }}>
                  {discount && <button type="button" className="small ghost" disabled={busy} onClick={removeCoupon}>Remove coupon</button>}
                  <button type="button" className="small" onClick={() => setOpen('coupon')}>{discount ? 'Change coupon' : 'Apply coupon'}</button>
                </span>
              )}
            </div>
          </section>

          {addons.length > 0 && (
            <section className="card" aria-labelledby="usage-title" style={SECTION_STYLE}>
              <div className={s.panelHead}>
                <h2 id="usage-title" style={TITLE_STYLE}>Usage</h2>
                {canEdit && !ended && <button type="button" className="small" onClick={() => setOpen('usage')}><Icon name="plus" size={14} /> Record usage</button>}
              </div>
              <div className={s.planFacts}>
                {addons.map((row) => (
                  <span key={row.id} className="chip">{row.name}: {Number(row.unbilled)} {row.unit_label}{Number(row.unbilled) === 1 ? '' : 's'} to bill · {money(row.price, cur)} each</span>
                ))}
              </div>
              {usage.length === 0 ? (
                <p className="muted" style={{ margin: 0 }}>Nothing recorded yet. Usage goes on the next bill.</p>
              ) : (
                <div className="table-wrap">
                  <table>
                    <thead><tr><th>When</th><th>Add-on</th><th className="num">Amount</th><th>Billed</th></tr></thead>
                    <tbody>
                      {usage.map((row) => (
                        <tr key={row.id}>
                          <td>{formatDate(row.recorded_at)}</td>
                          <td className="wrap">{row.addon}{row.note && <div className={s.sub}>{row.note}</div>}</td>
                          <td className="num">{Number(row.quantity)} {row.unit_label}</td>
                          <td>{row.billed ? <span className="badge paid">Billed</span> : <span className="badge new">Next bill</span>}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
            </section>
          )}

          <section className="card" aria-labelledby="invoices-title" style={SECTION_STYLE}>
            <h2 id="invoices-title" style={TITLE_STYLE}>Invoices</h2>
            {invoices.length === 0 ? (
              <EmptyState compact icon="invoice" title="No invoices yet"
                line={isDue ? 'This subscription is due. Use Bill due on the Subscriptions page to create its invoice.' : `The first one is created on ${formatDate(sub.next_billing_date)}.`}
                action={isDue && canEdit ? { label: 'Go to billing', href: '/dashboard/subscriptions/list' } : undefined} />
            ) : (
              <div className="table-wrap">
                <table className={s.collapse}>
                  <thead><tr><SortTh sortKey="invoice_date" sort={invoiceSort.sort} onSort={invoiceSort.toggle}>Invoice</SortTh><SortTh className={s.lo} sortKey="period_start" sort={invoiceSort.sort} onSort={invoiceSort.toggle}>Period</SortTh><SortTh sortKey="status" sort={invoiceSort.sort} onSort={invoiceSort.toggle}>Status</SortTh><SortTh numeric sortKey="amount" sort={invoiceSort.sort} onSort={invoiceSort.toggle}>Amount</SortTh><SortTh numeric sortKey="balance" sort={invoiceSort.sort} onSort={invoiceSort.toggle}>Owed</SortTh><th><span className="sr-only">Actions</span></th></tr></thead>
                  <tbody>
                    {invoiceSort.sorted.map((row) => (
                      <tr key={row.id}>
                        <td>{row.invoice_number}<div className={s.sub}>{formatDate(row.invoice_date)}{row.kind === 'proration' ? ' · plan change' : ''}</div></td>
                        <td className={`wrap ${s.lo}`}>{row.period_start ? `${formatDate(row.period_start)} → ${formatDate(row.period_end)}` : '—'}</td>
                        <td><InvoiceStatus status={row.status} due={row.due_date} /></td>
                        <td className="num">{money(row.amount, row.currency)}</td>
                        <td className="num">{Number(row.balance) > 0 ? money(row.balance, row.currency) : <span className="muted">—</span>}</td>
                        <td>{row.pay_token && ['sent', 'partial'].includes(row.status) && <div className="row-actions"><button type="button" onClick={() => copyPay(row.pay_token)}><Icon name="copy" size={14} /> Pay link</button></div>}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </section>
        </div>

        <div className="stack">
          <SubscriptionAutopay subId={sub.id} customerName={sub.customer_name} canEdit={canEdit} />
          <SubscriptionCredit subId={sub.id} canEdit={canEdit} />
          <SubscriptionPlanning subId={sub.id} canEdit={canEdit} />

          <section className="card" aria-labelledby="history-title" style={SECTION_STYLE}>
            <h2 id="history-title" style={TITLE_STYLE}>History</h2>
            <ol className={s.timeline}>
              {events.map((event) => {
                const [label, tone] = EVENTS[event.kind] || [humanize(event.kind), ''];
                const line = eventLine(event, cur);
                const delta = Number(event.mrr_after) - Number(event.mrr_before);
                return (
                  <li key={event.id} className={s.event}>
                    <span className={`${s.dot} ${tone ? s[tone] : ''}`} aria-hidden="true" />
                    <div style={{ minWidth: 0 }}>
                      <div className={s.eventTitle}>
                        {label}
                        {delta !== 0 && <span className={`small ${delta > 0 ? s.up : s.down}`}>{delta > 0 ? '+' : '−'}{money(Math.abs(delta))} MRR</span>}
                      </div>
                      {line && <div className="small" style={{ overflowWrap: 'anywhere' }}>{line}</div>}
                      <div className={s.eventMeta}>{new Date(event.at).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' })} · {ACTOR[event.actor] || event.actor}</div>
                    </div>
                  </li>
                );
              })}
            </ol>
          </section>

          {sub.notes && (
            <section className="card" aria-labelledby="notes-title" style={{ display: 'grid', gap: 8 }}>
              <h2 id="notes-title" style={TITLE_STYLE}>Notes</h2>
              <p style={{ margin: 0, whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{sub.notes}</p>
            </section>
          )}
        </div>
      </div>

      {open === 'edit' && <EditSubscriptionForm sub={sub} onClose={() => setOpen('')} onSaved={load} />}
      {open === 'change' && <ChangePlanForm sub={sub} onClose={() => setOpen('')} onSaved={load} />}
      {open === 'cancel' && <CancelForm sub={sub} onClose={() => setOpen('')} onSaved={load} />}
      {open === 'pause' && <PauseForm sub={sub} onClose={() => setOpen('')} onSaved={load} />}
      {open === 'coupon' && <ApplyCouponForm sub={sub} onClose={() => setOpen('')} onSaved={load} />}
      {open === 'usage' && <UsageForm sub={sub} addons={addons} onClose={() => setOpen('')} onSaved={load} />}
    </div>
  );
}

function ApplyCouponForm({ sub, onClose, onSaved }: { sub: any; onClose: () => void; onSaved: () => void }) {
  const [code, setCode] = useState('');
  const [coupons, setCoupons] = useState<any[]>([]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    rpc<any[]>('billing', 'list_coupons')
      .then((rows) => setCoupons((rows || []).filter((c) => c.is_active && (c.discount_type === 'percent' || c.currency === sub.currency))))
      .catch(() => undefined);
  }, []);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const result: any = await rpc('billing', 'apply_coupon', { p_sub: sub.id, p_code: code });
        toast.success('Coupon added', { detail: `${result?.active?.label || 'The discount'} comes off ${sub.customer_name}’s next bill.` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title="Apply coupon" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Coupon code
            <input required list="coupon-codes" maxLength={40} value={code} onChange={(e) => setCode(e.target.value.toUpperCase().replace(/\s/g, ''))} placeholder="WELCOME10" />
            <datalist id="coupon-codes">
              {coupons.map((c) => <option key={c.id} value={c.code}>{c.name} · {c.label}</option>)}
            </datalist>
          </label>
        </div>
        <p className="muted">A subscription has one coupon at a time, so this replaces any coupon it has now. Make codes on the <Link href="/dashboard/subscriptions/coupons">Coupons</Link> page.</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy || !code} className="primary">Apply</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
