import Link from 'next/link';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { api, formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/subscriptions.module.css';

// Shared by the Subscriptions pages: the words for each status, the pills and the forms.
// Every save goes to a billing.* database function, which checks the role and the rules itself.

export const STATUS_LABELS: Record<string, string> = {
  trial: 'Free trial',
  active: 'Active',
  past_due: 'Past due',
  paused: 'Paused',
  cancelled: 'Cancelled',
  expired: 'Ended'
};

// Borrows the badge colours in globals.css
const STATUS_CLASS: Record<string, string> = {
  trial: 'info', active: 'active', past_due: 'overdue', paused: 'waiting', cancelled: 'cancelled', expired: 'expired'
};

export const RUNNING = ['trial', 'active', 'past_due'];

export const REASONS: Record<string, string> = {
  too_expensive: 'Too expensive',
  missing_features: 'Missing something they need',
  switched: 'Switched to someone else',
  not_using: 'Not using it enough',
  support: 'Unhappy with the service',
  temporary: 'Only needed it for a while',
  business_closed: 'Business closed',
  other: 'Something else'
};

const INVOICE_CLASS: Record<string, string> = { draft: 'new', sent: 'sent', partial: 'partial', paid: 'paid', void: 'void', overdue: 'overdue' };
const INVOICE_LABELS: Record<string, string> = { draft: 'Draft', sent: 'Unpaid', partial: 'Part paid', paid: 'Paid', void: 'Void', overdue: 'Overdue' };

export function SubscriptionStatus({ sub }: { sub: { status: string; cancel_at_period_end?: boolean } }) {
  if (sub.cancel_at_period_end && RUNNING.includes(sub.status)) return <span className="badge waiting">Ends at period end</span>;
  return <span className={`badge ${STATUS_CLASS[sub.status] || ''}`}>{STATUS_LABELS[sub.status] || sub.status}</span>;
}

export function InvoiceStatus({ status, due }: { status: string; due?: string }) {
  const late = (status === 'sent' || status === 'partial') && due && due < today();
  const key = late ? 'overdue' : status;
  return <span className={`badge ${INVOICE_CLASS[key] || ''}`}>{INVOICE_LABELS[key] || status}</span>;
}

// "month", "3 months", "year"
export const every = (unit: string, count = 1) => (Number(count) === 1 ? unit : `${count} ${unit}s`);
export const perPeriod = (unit: string, count = 1) => (Number(count) === 1 ? `/${unit === 'month' ? 'mo' : unit === 'year' ? 'yr' : 'wk'}` : ` every ${count} ${unit}s`);
export const UNIT_LABELS: Record<string, string> = { week: 'Weekly', month: 'Monthly', year: 'Yearly' };
export const schedule = (unit: string, count = 1) => (Number(count) === 1 ? UNIT_LABELS[unit] || unit : `Every ${count} ${unit}s`);

export const percent = (value: number | string | null | undefined, digits = 1) =>
  value === null || value === undefined ? '—' : `${(Number(value) * 100).toFixed(digits).replace(/\.0$/, '')}%`;

const blank = (value: any) => (value === null || value === undefined ? '' : String(value));

// A plain date plus some days, kept in local time so it never slips a day across time zones
export const addDays = (date: string, days: number) => {
  const next = new Date(`${date}T00:00:00`);
  next.setDate(next.getDate() + days);
  return new Date(next.getTime() - next.getTimezoneOffset() * 60000).toISOString().slice(0, 10);
};

// The customers the suite knows about, for pickers
export function useCustomers() {
  const [customers, setCustomers] = useState<any[] | null>(null);
  useEffect(() => {
    api.get('/api/accounting/customers').then((list) => setCustomers(list || [])).catch(() => setCustomers([]));
  }, []);
  return customers;
}

export function usePlans(open = true) {
  const [plans, setPlans] = useState<any[] | null>(null);
  useEffect(() => {
    if (!open) return;
    rpc<any[]>('billing', 'list_plans').then(setPlans).catch(() => setPlans([]));
  }, [open]);
  return plans;
}

const priceIn = (plan: any, currency: string) => (plan?.prices || []).find((row: any) => row.currency === currency);

// ---------- Plan lines picker (used by new subscription and change plan) ----------

type Line = { plan_id: string; quantity: string };

function LinePicker({ plans, lines, currency, onChange, keep }: {
  plans: any[]; lines: Line[]; currency: string; onChange: (lines: Line[]) => void; keep?: string[];
}) {
  const usable = plans.filter((plan) => plan.is_active || keep?.includes(plan.id));
  const first = lines.map((line) => plans.find((plan) => plan.id === line.plan_id)).find(Boolean);
  const set = (index: number, patch: Partial<Line>) => onChange(lines.map((line, n) => (n === index ? { ...line, ...patch } : line)));
  return (
    <div className={s.lines}>
      {lines.map((line, index) => {
        const plan = plans.find((row) => row.id === line.plan_id);
        const price = priceIn(plan, currency);
        return (
          <div key={index} className={s.line}>
            <label>{index === 0 ? 'Plan' : `Plan ${index + 1}`}
              <select required value={line.plan_id} onChange={(e) => set(index, { plan_id: e.target.value })}>
                <option value="">Choose a plan</option>
                {usable.map((row) => {
                  const rowPrice = priceIn(row, currency);
                  const other = first && first.id !== row.id && (first.interval_unit !== row.interval_unit || first.interval_count !== row.interval_count);
                  const taken = lines.some((item, n) => n !== index && item.plan_id === row.id);
                  return (
                    <option key={row.id} value={row.id} disabled={taken || !!other || (!rowPrice && !keep?.includes(row.id))}>
                      {row.name} · {rowPrice ? `${money(rowPrice.price, currency)}${perPeriod(row.interval_unit, row.interval_count)}` : `no ${currency} price`}
                    </option>
                  );
                })}
              </select>
            </label>
            <label>Quantity<input type="number" min={1} max={100000} step={1} required value={line.quantity} onChange={(e) => set(index, { quantity: e.target.value })} /></label>
            <button type="button" className={s.iconButton} aria-label={`Remove ${plan?.name || 'this plan'}`} disabled={lines.length === 1}
              onClick={() => onChange(lines.filter((_, n) => n !== index))}><Icon name="x" size={16} /></button>
            {price && Number(price.setup_fee) > 0 && !keep?.includes(line.plan_id) && (
              <span className="muted small" style={{ gridColumn: '1 / -1', marginTop: -4 }}>One-off setup fee {money(price.setup_fee, currency)} on the first invoice</span>
            )}
          </div>
        );
      })}
      {lines.length < 20 && (
        <div><button type="button" className="ghost small" onClick={() => onChange([...lines, { plan_id: '', quantity: '1' }])}><Icon name="plus" size={14} /> Add another plan</button></div>
      )}
    </div>
  );
}

const linesTotal = (plans: any[], lines: Line[], currency: string) =>
  lines.reduce((sum, line) => sum + Number(priceIn(plans.find((plan) => plan.id === line.plan_id), currency)?.price || 0) * Number(line.quantity || 0), 0);

// ---------- New subscription ----------

export function SubscriptionForm({ onClose, onSaved, customerId }: { onClose: () => void; onSaved: (id: string) => void; customerId?: string }) {
  const customers = useCustomers();
  const plans = usePlans();
  const [settings, setSettings] = useState<any>(null);
  const [form, setForm] = useState({
    customer_id: customerId || '', currency: '', start_date: today(), end_date: '', auto_renew: true, pay_link: 'none',
    due_days: '', notes: '', skip_trial: false
  });
  const [lines, setLines] = useState<Line[]>([{ plan_id: '', quantity: '1' }]);
  const [error, setError] = useState('');
  const set = (key: string, value: any) => setForm((current) => ({ ...current, [key]: value }));

  useEffect(() => {
    rpc('billing', 'get_settings').then(setSettings).catch(() => setSettings({ base_currency: 'USD', due_days: 14 }));
  }, []);
  const currency = form.currency || settings?.base_currency || 'USD';
  const currencies = useMemo(() => {
    const all = new Set<string>([settings?.base_currency || 'USD']);
    for (const plan of plans || []) for (const price of plan.prices || []) all.add(price.currency);
    return Array.from(all).sort();
  }, [plans, settings]);

  const chosen = lines.map((line) => (plans || []).find((plan) => plan.id === line.plan_id)).filter(Boolean);
  const trial = form.skip_trial ? 0 : Math.max(0, ...chosen.map((plan: any) => Number(plan.trial_days || 0)));
  const total = linesTotal(plans || [], lines, currency);
  const firstBill = form.start_date ? addDays(form.start_date, trial) : '';
  const unit = (chosen[0] as any)?.interval_unit;
  const count = (chosen[0] as any)?.interval_count;

  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const id = await rpc<string>('billing', 'create_subscription', {
          p_data: {
            customer_id: form.customer_id, currency, start_date: form.start_date, end_date: form.end_date || null,
            auto_renew: form.auto_renew, pay_link: form.pay_link, due_days: form.due_days, notes: form.notes, skip_trial: form.skip_trial,
            lines: lines.map((line) => ({ plan_id: line.plan_id, quantity: Number(line.quantity) }))
          }
        });
        const name = customers?.find((row) => row.id === form.customer_id)?.name || 'The customer';
        toast.success('Subscription started', {
          detail: trial > 0 ? `${name} is on a ${trial}-day free trial. First bill ${formatDate(firstBill)}.` : `${name} is subscribed. First bill ${formatDate(firstBill)}.`
        });
        await onSaved(id);
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const noPlans = plans && plans.filter((plan) => plan.is_active).length === 0;

  return (
    <Modal title="New subscription" onClose={onClose}>
      {noPlans ? (
        <>
          <p>Make a plan first. A plan is what you sell on repeat, like a monthly supply box, with its price and how often it bills.</p>
          <div className="form-actions">
            <Link className="button primary" href="/dashboard/subscriptions/plans?new=1">New plan</Link>
            <button type="button" onClick={onClose}>Cancel</button>
          </div>
        </>
      ) : (
        <form onSubmit={submit}>
          <div className="form-grid">
            <label style={{ gridColumn: '1 / -1' }}>Customer
              <select required value={form.customer_id} onChange={(e) => set('customer_id', e.target.value)}>
                <option value="">{customers ? 'Choose a customer' : 'Loading customers…'}</option>
                {(customers || []).map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}
              </select>
            </label>
            {currencies.length > 1 && (
              <label>Currency
                <select value={currency} onChange={(e) => set('currency', e.target.value)}>
                  {currencies.map((code) => <option key={code} value={code}>{code}</option>)}
                </select>
              </label>
            )}
            <label>Starts<input type="date" required value={form.start_date} onChange={(e) => set('start_date', e.target.value)} /></label>
          </div>

          <fieldset className={s.fieldset}>
            <legend>What they get</legend>
            {plans ? <LinePicker plans={plans} lines={lines} currency={currency} onChange={setLines} /> : <p className="muted">Loading plans…</p>}
          </fieldset>

          <fieldset className={s.fieldset}>
            <legend>Billing</legend>
            <div className="form-grid">
              <label>Payment
                <select value={form.pay_link} onChange={(e) => set('pay_link', e.target.value)}>
                  <option value="none">Invoice only</option>
                  <option value="online">Invoice with a pay online link</option>
                </select>
              </label>
              <label>Payment terms (days)
                <input type="number" min={0} max={365} step={1} placeholder={`${settings?.due_days ?? 14} (your default)`} value={form.due_days} onChange={(e) => set('due_days', e.target.value)} />
              </label>
              <label>Ends on (optional)<input type="date" value={form.end_date} min={form.start_date} onChange={(e) => set('end_date', e.target.value)} /></label>
            </div>
            <label className="check"><input type="checkbox" checked={form.auto_renew} onChange={(e) => set('auto_renew', e.target.checked)} /> Renew automatically</label>
            {chosen.some((plan: any) => Number(plan.trial_days) > 0) && (
              <label className="check"><input type="checkbox" checked={form.skip_trial} onChange={(e) => set('skip_trial', e.target.checked)} /> Skip the free trial and bill from the start date</label>
            )}
          </fieldset>

          <label style={{ marginTop: 14 }}>Notes<textarea rows={2} maxLength={2000} value={form.notes} onChange={(e) => set('notes', e.target.value)} placeholder="Delivery address, contact, anything the team should know" /></label>

          {total > 0 && (
            <dl className={s.summary} style={{ marginTop: 14 }}>
              <div><dt>Each {unit ? every(unit, count) : 'period'}</dt><dd>{money(total, currency)}</dd></div>
              {trial > 0 && <div><dt>Free trial</dt><dd>{trial} days</dd></div>}
              <div className={s.total}><dt>First bill</dt><dd>{formatDate(firstBill)}</dd></div>
            </dl>
          )}
          {error && <p className="error">{error}</p>}
          <div className="form-actions">
            <button disabled={busy || !plans} className="primary">Start subscription</button>
            <button type="button" onClick={onClose}>Cancel</button>
          </div>
        </form>
      )}
    </Modal>
  );
}

// ---------- Edit terms ----------

export function EditSubscriptionForm({ sub, onClose, onSaved }: { sub: any; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    pay_link: sub.pay_link || 'none', end_date: blank(sub.end_date), auto_renew: sub.auto_renew !== false,
    due_days: blank(sub.due_days), notes: blank(sub.notes)
  });
  const [error, setError] = useState('');
  const set = (key: string, value: any) => setForm((current) => ({ ...current, [key]: value }));
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('billing', 'update_subscription', { p_sub: sub.id, p_data: { ...form, end_date: form.end_date || null } });
        toast.success('Subscription saved', { detail: `${sub.number} · ${sub.customer_name}` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Edit ${sub.number}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Payment
            <select value={form.pay_link} onChange={(e) => set('pay_link', e.target.value)}>
              <option value="none">Invoice only</option>
              <option value="online">Invoice with a pay online link</option>
            </select>
          </label>
          <label>Payment terms (days)<input type="number" required min={0} max={365} step={1} value={form.due_days} onChange={(e) => set('due_days', e.target.value)} /></label>
          <label>Ends on<input type="date" value={form.end_date} min={sub.start_date} onChange={(e) => set('end_date', e.target.value)} /></label>
        </div>
        <label className="check"><input type="checkbox" checked={form.auto_renew} onChange={(e) => set('auto_renew', e.target.checked)} /> Renew automatically</label>
        <label style={{ marginTop: 14 }}>Notes<textarea rows={3} maxLength={2000} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button disabled={busy} className="primary">Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// ---------- Change plans, with a preview of the proration ----------

export function ChangePlanForm({ sub, onClose, onSaved }: { sub: any; onClose: () => void; onSaved: () => void }) {
  const plans = usePlans();
  const keep = (sub.lines || []).map((line: any) => line.plan_id);
  const [lines, setLines] = useState<Line[]>((sub.lines || []).map((line: any) => ({ plan_id: line.plan_id, quantity: String(line.quantity) })));
  const [date, setDate] = useState(today());
  const [preview, setPreview] = useState<any>(null);
  const [error, setError] = useState('');
  const ready = lines.every((line) => line.plan_id && Number(line.quantity) >= 1);
  const payload = JSON.stringify(lines.map((line) => ({ plan_id: line.plan_id, quantity: Number(line.quantity) })));

  useEffect(() => {
    if (!ready) return setPreview(null);
    let live = true;
    const timer = setTimeout(() => {
      rpc('billing', 'change_subscription', { p_sub: sub.id, p_lines: JSON.parse(payload), p_date: date, p_preview: true })
        .then((data) => { if (live) { setPreview(data); setError(''); } })
        .catch((err) => { if (live) { setPreview(null); setError(err.message); } });
    }, 250);
    return () => { live = false; clearTimeout(timer); };
  }, [payload, date, ready]);

  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const result = await rpc<any>('billing', 'change_subscription', { p_sub: sub.id, p_lines: JSON.parse(payload), p_date: date, p_preview: false });
        const net = Number(result?.net || 0);
        toast.success('Plan changed', {
          detail: net > 0 ? `An invoice for ${money(net, sub.currency)} covers the rest of this period.`
            : net < 0 ? `${money(-net, sub.currency)} credit comes off the next bill.`
              : `From the next bill it is ${money(result?.new_amount, sub.currency)} each ${every(sub.interval_unit, sub.interval_count)}.`
        });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const net = Number(preview?.net || 0);
  return (
    <Modal title={`Change plans on ${sub.number}`} onClose={onClose}>
      <form onSubmit={submit}>
        {plans ? <LinePicker plans={plans.filter((plan) => plan.interval_unit === sub.interval_unit && plan.interval_count === sub.interval_count)} lines={lines} currency={sub.currency} onChange={setLines} keep={keep} /> : <p className="muted">Loading plans…</p>}
        <div className="form-grid" style={{ marginTop: 14 }}>
          <label>Change from<input type="date" required value={date} onChange={(e) => setDate(e.target.value)} /></label>
        </div>
        {preview && (
          <dl className={s.summary} style={{ marginTop: 14 }}>
            <div><dt>Now</dt><dd>{money(preview.old_amount, sub.currency)} / {every(sub.interval_unit, sub.interval_count)}</dd></div>
            <div><dt>After the change</dt><dd>{money(preview.new_amount, sub.currency)} / {every(sub.interval_unit, sub.interval_count)}</dd></div>
            {preview.prorated ? (
              <>
                <div><dt>Credit for {preview.days_left} unused days</dt><dd>−{money(preview.credit, sub.currency)}</dd></div>
                <div><dt>New plans for those days</dt><dd>{money(preview.charge, sub.currency)}</dd></div>
                <div className={s.total}><dt>{net > 0 ? 'Invoiced now' : net < 0 ? 'Credit for the next bill' : 'Nothing to settle'}</dt><dd>{money(Math.abs(net), sub.currency)}</dd></div>
              </>
            ) : (
              <div className={s.total}><dt>Nothing is charged now</dt><dd>New price from the next bill</dd></div>
            )}
          </dl>
        )}
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button disabled={busy || !preview} className="primary">{net > 0 ? `Change and invoice ${money(net, sub.currency)}` : 'Change plans'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// ---------- Cancel ----------

export function CancelForm({ sub, onClose, onSaved }: { sub: any; onClose: () => void; onSaved: () => void }) {
  const canWait = ['active', 'past_due'].includes(sub.status) && !!sub.current_period_start;
  const [when, setWhen] = useState(canWait ? 'period_end' : 'now');
  const [reason, setReason] = useState('');
  const [note, setNote] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('billing', 'cancel_subscription', { p_sub: sub.id, p_when: when, p_reason: reason, p_note: note });
        toast.success(when === 'now' ? 'Subscription cancelled' : 'Cancellation scheduled', {
          detail: when === 'now' ? `${sub.customer_name} won’t be billed again.` : `${sub.customer_name} keeps it until ${formatDate(sub.next_billing_date)}.`
        });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Cancel ${sub.number}`} onClose={onClose}>
      <form onSubmit={submit}>
        <fieldset className={s.fieldset} style={{ marginTop: 0 }}>
          <legend>When should it end?</legend>
          <div className={s.reasonsPick}>
            {canWait && (
              <label className={s.choice}><input type="radio" name="when" value="period_end" checked={when === 'period_end'} onChange={() => setWhen('period_end')} />At the end of this period ({formatDate(sub.next_billing_date)})</label>
            )}
            <label className={s.choice}><input type="radio" name="when" value="now" checked={when === 'now'} onChange={() => setWhen('now')} />Right now</label>
          </div>
        </fieldset>
        <fieldset className={s.fieldset}>
          <legend>Why is {sub.customer_name} leaving?</legend>
          <div className={s.reasonsPick}>
            {Object.entries(REASONS).map(([key, label]) => (
              <label key={key} className={s.choice}><input type="radio" name="reason" required value={key} checked={reason === key} onChange={() => setReason(key)} />{label}</label>
            ))}
          </div>
          <label>What did they say? (optional)<textarea rows={2} maxLength={500} value={note} onChange={(e) => setNote(e.target.value)} /></label>
        </fieldset>
        <p className="muted small">The reason feeds your churn report. You can bring the subscription back later.</p>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button disabled={busy || !reason} className="danger">{when === 'now' ? 'Cancel now' : 'Cancel at period end'}</button>
          <button type="button" onClick={onClose}>Keep it</button>
        </div>
      </form>
    </Modal>
  );
}

// ---------- Pause ----------

export function PauseForm({ sub, onClose, onSaved }: { sub: any; onClose: () => void; onSaved: () => void }) {
  const [note, setNote] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('billing', 'pause_subscription', { p_sub: sub.id, p_note: note });
        toast.success('Subscription paused', { detail: `${sub.customer_name} won’t be billed until you resume it.` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Pause ${sub.number}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p>Billing stops while it is paused. When you resume, the next bill is on the later of {formatDate(sub.next_billing_date)} or the day you resume.</p>
        <label>Note (optional)<input maxLength={300} value={note} onChange={(e) => setNote(e.target.value)} placeholder="Closed for the holidays" /></label>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button disabled={busy} className="primary">Pause billing</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// ---------- Usage ----------

export function UsageForm({ sub, addons, onClose, onSaved }: { sub: any; addons: any[]; onClose: () => void; onSaved: () => void }) {
  const [addon, setAddon] = useState(addons[0]?.id || '');
  const [quantity, setQuantity] = useState('');
  const [note, setNote] = useState('');
  const [error, setError] = useState('');
  const chosen = addons.find((row) => row.id === addon);
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('billing', 'record_usage', { p_sub: sub.id, p_addon: addon, p_quantity: Number(quantity), p_note: note, p_at: null });
        toast.success('Usage recorded', { detail: `${quantity} ${chosen?.unit_label || 'units'} of ${chosen?.name} go on the next bill.` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="Record usage" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Add-on
            <select required value={addon} onChange={(e) => setAddon(e.target.value)}>
              {addons.map((row) => <option key={row.id} value={row.id}>{row.name} · {money(row.price, sub.currency)} per {row.unit_label}</option>)}
            </select>
          </label>
          <label>How many {chosen?.unit_label ? `${chosen.unit_label}s` : ''}<input type="number" required min="0.001" step="any" value={quantity} onChange={(e) => setQuantity(e.target.value)} /></label>
          <label style={{ gridColumn: '1 / -1' }}>Note (optional)<input maxLength={300} value={note} onChange={(e) => setNote(e.target.value)} placeholder="Delivered with the October box" /></label>
        </div>
        {chosen && Number(quantity) > 0 && <p className="muted">Adds {money(Number(quantity) * Number(chosen.price), sub.currency)} to the next bill.</p>}
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button disabled={busy || !addon} className="primary">Record</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// ---------- Run billing ----------

export function RunBillingForm({ due, onClose, onSaved }: { due?: number; onClose: () => void; onSaved: () => void }) {
  const [through, setThrough] = useState(today());
  const [links, setLinks] = useState(true);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const result = await rpc<any>('billing', 'run_billing', { p_through: through, p_links: links });
        const failed: any[] = result?.failed || [];
        const made = Number(result?.invoices || 0);
        if (made || result?.ended) {
          toast.success(made ? `${made} invoice${made === 1 ? '' : 's'} created` : 'Billing is up to date', {
            detail: [result?.ended ? `${result.ended} subscription${result.ended === 1 ? '' : 's'} ended` : '', result?.payment_links ? `${result.payment_links} pay links added` : ''].filter(Boolean).join(' · ') || 'Find them under Accounting, Invoices.'
          });
        } else {
          toast.info('Nothing was due', { detail: `No subscription bills on or before ${formatDate(through)}.` });
        }
        if (failed.length) toast.error(`${failed.length} could not be billed`, { detail: failed.map((row: any) => row.error || row.message || row.number).filter(Boolean).join('; ') });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="Bill due subscriptions" onClose={onClose}>
      <form onSubmit={submit}>
        <p>{due === undefined ? '' : due ? `${due} subscription${due === 1 ? ' is' : 's are'} due. ` : 'Nothing looks due today. '}This creates an invoice for every period that starts on or before the date below, ends trials that are over and closes subscriptions set to end. Invoices appear under Accounting.</p>
        <div className="form-grid">
          <label>Bill everything due up to<input type="date" required value={through} onChange={(e) => setThrough(e.target.value)} /></label>
        </div>
        <label className="check"><input type="checkbox" checked={links} onChange={(e) => setLinks(e.target.checked)} /> Add a pay online link to invoices for customers who pay online</label>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button disabled={busy} className="primary">{busy ? 'Billing…' : 'Create invoices'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// ---------- Plan form ----------

type Price = { currency: string; price: string; setup_fee: string };
type Addon = { id?: string; name: string; unit_label: string; price: string };

export function PlanForm({ plan, currency, onClose, onSaved }: { plan?: any; currency: string; onClose: () => void; onSaved: (id: string) => void }) {
  const [taxes, setTaxes] = useState<any[]>([]);
  const [form, setForm] = useState({
    name: blank(plan?.name), description: blank(plan?.description), interval_unit: plan?.interval_unit || 'month',
    interval_count: blank(plan?.interval_count || 1), trial_days: blank(plan?.trial_days || 0), tax_rate_id: blank(plan?.tax_rate_id),
    portal_quantity: !!plan?.portal_quantity
  });
  const [prices, setPrices] = useState<Price[]>(
    plan?.prices?.length ? plan.prices.map((row: any) => ({ currency: row.currency, price: blank(row.price), setup_fee: Number(row.setup_fee) ? blank(row.setup_fee) : '' }))
      : [{ currency, price: '', setup_fee: '' }]
  );
  const [addons, setAddons] = useState<Addon[]>(
    (plan?.addons || []).map((row: any) => ({ id: row.id, name: row.name, unit_label: row.unit_label, price: blank(row.prices?.[prices[0]?.currency || currency] ?? Object.values(row.prices || {})[0]) }))
  );
  const [error, setError] = useState('');
  const set = (key: string, value: any) => setForm((current) => ({ ...current, [key]: value }));

  useEffect(() => {
    api.get('/api/accounting/tax-rates').then((list) => setTaxes(list || [])).catch(() => setTaxes([]));
  }, []);

  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const clean = prices.map((row) => ({ currency: row.currency.trim().toUpperCase(), price: row.price.trim(), setup_fee: row.setup_fee.trim() || '0' }));
        const id = await rpc<string>('billing', 'save_plan', {
          p_id: plan?.id || null,
          p_data: {
            ...form, interval_count: Number(form.interval_count || 1), trial_days: Number(form.trial_days || 0),
            tax_rate_id: form.tax_rate_id || null, prices: clean,
            // Add-ons are priced per unit in every currency the plan sells in
            addons: addons.filter((row) => row.name.trim()).map((row) => ({
              ...(row.id ? { id: row.id } : {}), name: row.name.trim(), unit_label: row.unit_label.trim() || 'unit',
              prices: Object.fromEntries(clean.map((price) => [price.currency, row.price.trim() || '0']))
            }))
          }
        });
        toast.success(plan ? 'Plan saved' : 'Plan created', {
          detail: `${form.name} · ${money(clean[0].price, clean[0].currency)}${perPeriod(form.interval_unit, Number(form.interval_count || 1))}`
        });
        await onSaved(id);
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const setPrice = (index: number, patch: Partial<Price>) => setPrices((rows) => rows.map((row, n) => (n === index ? { ...row, ...patch } : row)));
  const setAddon = (index: number, patch: Partial<Addon>) => setAddons((rows) => rows.map((row, n) => (n === index ? { ...row, ...patch } : row)));
  const locked = Number(plan?.subscribers || 0) > 0;

  return (
    <Modal title={plan ? `Edit ${plan.name}` : 'New plan'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Name<input required maxLength={120} value={form.name} onChange={(e) => set('name', e.target.value)} placeholder="Office Essentials Box" /></label>
          <label>Bills
            <select value={form.interval_unit} disabled={locked} onChange={(e) => set('interval_unit', e.target.value)}>
              <option value="week">Weekly</option>
              <option value="month">Monthly</option>
              <option value="year">Yearly</option>
            </select>
          </label>
          <label>Every how many {form.interval_unit}s<input type="number" min={1} max={36} step={1} required disabled={locked} value={form.interval_count} onChange={(e) => set('interval_count', e.target.value)} /></label>
          <label>Free trial (days)<input type="number" min={0} max={365} step={1} value={form.trial_days} onChange={(e) => set('trial_days', e.target.value)} /></label>
          {taxes.length > 0 && (
            <label>Tax
              <select value={form.tax_rate_id} onChange={(e) => set('tax_rate_id', e.target.value)}>
                <option value="">No tax</option>
                {taxes.map((row) => <option key={row.id} value={row.id}>{row.name}{row.rate !== undefined ? ` (${Number(row.rate)}%)` : ''}</option>)}
              </select>
            </label>
          )}
          <label style={{ gridColumn: '1 / -1' }}>Description<textarea rows={2} maxLength={1000} value={form.description} onChange={(e) => set('description', e.target.value)} placeholder="What the customer gets each time" /></label>
        </div>
        {locked && <p className="muted small">Subscriptions use this plan, so how often it bills is fixed. Make a new plan for a different schedule.</p>}

        <fieldset className={s.fieldset}>
          <legend>Price</legend>
          <div className={s.lines}>
            {prices.map((row, index) => (
              <div key={index} className={`${s.line} ${s.lineWide}`}>
                <label>Price per {every(form.interval_unit, Number(form.interval_count || 1))}<input type="number" required min="0" step="0.01" inputMode="decimal" value={row.price} onChange={(e) => setPrice(index, { price: e.target.value })} /></label>
                <label>Currency<input required maxLength={3} pattern="[A-Za-z]{3}" value={row.currency} onChange={(e) => setPrice(index, { currency: e.target.value.toUpperCase() })} /></label>
                <label>Setup fee<input type="number" min="0" step="0.01" placeholder="None" value={row.setup_fee} onChange={(e) => setPrice(index, { setup_fee: e.target.value })} /></label>
                <button type="button" className={s.iconButton} aria-label={`Remove the ${row.currency || 'new'} price`} disabled={prices.length === 1}
                  onClick={() => setPrices((rows) => rows.filter((_, n) => n !== index))}><Icon name="x" size={16} /></button>
              </div>
            ))}
            <div><button type="button" className="ghost small" onClick={() => setPrices((rows) => [...rows, { currency: '', price: '', setup_fee: '' }])}><Icon name="plus" size={14} /> Price in another currency</button></div>
          </div>
        </fieldset>

        <fieldset className={s.fieldset}>
          <legend>Usage add-ons (optional)</legend>
          <p className="muted small" style={{ margin: 0 }}>Extras billed by how much is used, like extra reams or coffee bags. Record usage on a subscription and it goes on the next bill.</p>
          <div className={s.lines}>
            {addons.map((row, index) => (
              <div key={row.id || index} className={`${s.line} ${s.lineWide}`}>
                <label>Add-on name<input required maxLength={120} value={row.name} onChange={(e) => setAddon(index, { name: e.target.value })} placeholder="Extra paper ream" /></label>
                <label>Unit<input maxLength={40} value={row.unit_label} onChange={(e) => setAddon(index, { unit_label: e.target.value })} placeholder="ream" /></label>
                <label>Price per unit<input type="number" required min="0" step="0.0001" value={row.price} onChange={(e) => setAddon(index, { price: e.target.value })} /></label>
                <button type="button" className={s.iconButton} aria-label={`Remove ${row.name || 'this add-on'}`} onClick={() => setAddons((rows) => rows.filter((_, n) => n !== index))}><Icon name="x" size={16} /></button>
              </div>
            ))}
            {addons.length < 10 && <div><button type="button" className="ghost small" onClick={() => setAddons((rows) => [...rows, { name: '', unit_label: '', price: '' }])}><Icon name="plus" size={14} /> Add a usage add-on</button></div>}
          </div>
        </fieldset>

        <label className="check"><input type="checkbox" checked={form.portal_quantity} onChange={(e) => set('portal_quantity', e.target.checked)} /> Customers may change the quantity themselves</label>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button disabled={busy} className="primary">{plan ? 'Save plan' : 'Create plan'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
