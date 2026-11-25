import { FormEvent, KeyboardEvent, useEffect, useState } from 'react';
import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import AccountingNav from '@/components/AccountingNav';
import { Amount, Facts, PageHead, StatusPill, rowOpener, styles } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import CurrencyFields from '@/components/CurrencyFields';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

const FREQUENCIES: Record<string, string> = { weekly: 'Week', monthly: 'Month', quarterly: 'Quarter', yearly: 'Year' };

const blankLine = { description: '', account_id: '', amount: '', tax_rate_id: '', cost_center_id: '' };
const blankPlan = {
  name: '', vendor_id: '', vendor_ref: '', frequency: 'monthly', start_date: '', end_date: '', due_days: '30',
  currency: '', exchange_rate: '1', notes: '', auto_approve: false, line_items: [blankLine]
};

type Options = { base_currency: string; vendors: any[]; accounts: any[]; tax_rates: any[]; cost_centers: any[] };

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

export default function RecurringBills() {
  return <AppShell><RecurringBillsApp /></AppShell>;
}

function RecurringBillsApp() {
  const [plans, setPlans] = useState<any[]>([]);
  const [options, setOptions] = useState<Options>({ base_currency: '', vendors: [], accounts: [], tax_rates: [], cost_centers: [] });
  const [openId, setOpenId] = useState('');
  const [through, setThrough] = useState(today());
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [form, setForm] = useState<any>(null);
  const [show, setShow] = useState<'all' | 'active' | 'paused'>('all');
  const [q, setQ] = useState('');
  const canEdit = useAccount()?.canEdit !== false;
  const newPlan = () => setForm({ ...blankPlan, start_date: today() });

  const load = async () => {
    try {
      const data = await rpc<any>('accounting', 'recurring_bill_list');
      setPlans(data.plans || []);
      setOptions(data.options);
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

  const { busy, run: once } = useSubmit();
  const generate = () => once(async () => {
    try {
      const result = await rpc<any>('accounting', 'run_recurring_bills', { p_through: through });
      await load();
      const problems: any[] = result.problems || [];
      if (result.created) {
        toast.success('Bills created', {
          detail: `${result.created} ${result.created === 1 ? 'bill is' : 'bills are'} under Bills${result.approved ? `, ${result.approved} approved` : ', as drafts to approve'}.`
        });
      } else if (!problems.length) {
        toast.info('Nothing is due yet', { detail: `No plan has a bill due through ${formatDate(through)}` });
      }
      if (problems.length) {
        toast.error(`${problems.length} ${problems.length === 1 ? 'plan' : 'plans'} stopped`, { detail: problems.map((row) => `${row.plan}: ${row.message}`).join(' ') });
      }
    } catch (err: any) {
      setError(err.message);
    }
  });

  const setActive = (plan: any, active: boolean): Promise<void> => once(async () => {
    try {
      await rpc('accounting', 'recurring_bill_set_active', { p_id: plan.id, p_active: active });
      await load();
      toast.success(active ? 'Plan resumed' : 'Plan paused', {
        detail: active ? `${plan.name} creates bills again` : `${plan.name} won't create bills until you resume it`,
        action: { label: 'Undo', onClick: () => { setActive(plan, !active); } }
      });
    } catch (err: any) {
      setError(err.message);
    }
  });

  const remove = async (plan: any) => {
    if (!(await confirmDialog(`Delete the plan ${plan.name}? Bills it already created stay as they are.`))) return;
    once(async () => {
      try {
        await rpc('accounting', 'recurring_plan_delete', { p_kind: 'bill', p_id: plan.id });
        setOpenId('');
        await load();
        toast.success('Plan deleted', { detail: 'Bills it created are still under Bills.' });
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const open = plans.find((plan) => plan.id === openId);
  const activeCount = plans.filter((plan) => plan.is_active).length;
  const due = plans.filter((plan) => plan.is_active && plan.next_on && plan.next_on <= today());
  const stopped = plans.filter((plan) => plan.is_active && plan.last_problem);
  const needle = q.trim().toLowerCase();
  const shown = plans.filter((plan) => (show === 'all' || (show === 'active') === !!plan.is_active)
    && (!needle || `${plan.name} ${plan.vendor || ''} ${plan.vendor_ref || ''}`.toLowerCase().includes(needle)));
  const editPlan = (plan: any) => setForm({
    ...plan, vendor_ref: plan.vendor_ref || '', end_date: plan.end_date || '', notes: plan.notes || '', due_days: String(plan.due_days),
    exchange_rate: String(plan.exchange_rate), line_items: plan.line_items.map((line: any) => ({ ...blankLine, ...line, amount: String(line.amount) }))
  });

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Recurring bills" line="Rent, subscriptions and other bills that repeat. Bills are created when you run this, as drafts unless you choose to approve them straight away.">
        {canEdit && <button className="primary" onClick={newPlan}>New recurring bill</button>}
      </PageHead>

      <ErrorNotice title="Recurring bills didn't load" message={error} onRetry={() => { load(); }} />
      {!loading && <p className="sr-only" role="status" aria-live="polite">{`${plans.length} ${plans.length === 1 ? 'recurring bill' : 'recurring bills'}`}</p>}

      {(due.length > 0 || stopped.length > 0) && (
        <div className={`card ${styles.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {due.length > 0 && <li>{due.length} {due.length === 1 ? 'plan has a bill' : 'plans have bills'} due: {due.map((plan) => plan.name).join(', ')}. Create them below.</li>}
            {stopped.map((plan) => <li key={plan.id}>{plan.name} stopped last time: {plan.last_problem}</li>)}
          </ul>
        </div>
      )}

      {canEdit && plans.length > 0 && (
        <div className="card">
          <div className="report-filters">
            <label>Create bills due through<input type="date" value={through} onChange={(e) => setThrough(e.target.value)} /></label>
          </div>
          <div className="form-actions"><button disabled={!through || busy} onClick={generate}>Create due bills</button></div>
        </div>
      )}

      {loading ? <SkeletonTable rows={4} columns={7} /> : plans.length === 0 ? (
        <div className="card">
          <EmptyState icon="clock" title="No recurring bills yet" line="Set up rent, software or a service contract once, and create each bill in one click."
            action={canEdit ? (options.vendors.length ? { label: 'New recurring bill', onClick: newPlan } : { label: 'Add a vendor', href: '/dashboard/accounting/vendors?new=1' }) : undefined} />
        </div>
      ) : (
        <div className="card table-wrap">
          <div className={styles.listBar}>
            <label className={styles.search}><span className="sr-only">Search recurring bills</span>
              <input type="search" placeholder="Search name or vendor" value={q} onChange={(e) => setQ(e.target.value)} />
            </label>
            <Segmented size="sm" label="Plan status" value={show} onChange={setShow} options={[
              { value: 'all', label: `All ${plans.length}` },
              { value: 'active', label: `Active ${activeCount}` },
              { value: 'paused', label: `Paused ${plans.length - activeCount}` }
            ]} />
          </div>
          {shown.length === 0 ? (
            <EmptyState compact icon="search" title="No plans match" line="Try another search or status."
              action={{ label: 'Clear filters', onClick: () => { setQ(''); setShow('all'); } }} />
          ) : (
            <table className={styles.collapse}>
              <thead><tr><th>Name</th><th>Vendor</th><th className={styles.lo}>Every</th><th className={styles.lo}>Next bill</th><th className="num">Before tax</th><th>Status</th><th /></tr></thead>
              <tbody>
                {shown.map((plan) => (
                  <tr key={plan.id} {...openable(`Open recurring bill ${plan.name}`, () => setOpenId(plan.id))}>
                    <td className="wrap">{plan.name}{plan.last_problem && <span className={styles.rowSub} style={{ color: 'var(--danger)' }}>Stopped: {plan.last_problem}</span>}</td>
                    <td className="wrap">{plan.vendor}</td>
                    <td className={styles.lo}>{FREQUENCIES[plan.frequency] || plan.frequency}</td>
                    <td className={styles.lo}>{plan.next_on ? formatDate(plan.next_on) : 'Finished'}</td>
                    <td className="num"><Amount value={plan.net} currency={plan.currency} /></td>
                    <td><StatusPill status={plan.is_active ? 'active' : 'paused'} /></td>
                    <td>
                      {canEdit && (
                        <div className="row-actions">
                          <button className="small" onClick={() => editPlan(plan)}>Edit</button>
                          <button className="small" disabled={busy} onClick={() => setActive(plan, !plan.is_active)}>{plan.is_active ? 'Pause' : 'Resume'}</button>
                        </div>
                      )}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </div>
      )}

      <Drawer open={!!open} title={open?.name || ''} subtitle={open?.vendor} onClose={() => setOpenId('')}
        footer={open && (
          <>
            {canEdit && <button className="danger" disabled={busy} onClick={() => remove(open)}>Delete plan</button>}
            {canEdit && <button onClick={() => { setOpenId(''); editPlan(open); }}>Edit</button>}
            <Link className="button" href="/dashboard/accounting/bills">Go to bills</Link>
          </>
        )}>
        {open && (
          <>
            <Facts items={[
              ['Vendor', open.vendor], ['Their reference', open.vendor_ref || '—'], ['Every', FREQUENCIES[open.frequency] || open.frequency],
              ['From', formatDate(open.start_date)], ['Until', open.end_date ? formatDate(open.end_date) : 'No end date'],
              ['Next bill', open.next_on ? formatDate(open.next_on) : 'Finished'], ['Due after', `${open.due_days} days`],
              ['Approve straight away', open.auto_approve ? 'Yes, when your approval rules allow it' : 'No, created as drafts'],
              ['Bills created', open.runs_done], ['Set up by', open.created_by_name || '—'],
              ['Status', <StatusPill key="s" status={open.is_active ? 'active' : 'paused'} />]
            ]} />
            {open.last_problem && <p className="error">Last run: {open.last_problem}</p>}
            <h3>Lines</h3>
            <table className={styles.mini}>
              <tbody>
                {open.line_items.map((line: any, index: number) => {
                  const account = options.accounts.find((row) => row.id === line.account_id);
                  return <tr key={index}><td className="wrap">{line.description || (account ? `${account.code} ${account.name}` : 'Line')}</td><td className="num"><Amount value={line.amount} currency={open.currency} /></td></tr>;
                })}
              </tbody>
            </table>
            <h3>Recent bills</h3>
            {open.runs.length === 0 ? <p className="muted">None yet.</p> : (
              <table className={styles.mini}>
                <tbody>
                  {open.runs.map((row: any) => (
                    <tr key={row.run_date}>
                      <td>{formatDate(row.run_date)}</td>
                      <td>{row.bill_id ? <Link href={`/dashboard/accounting/bills?open=${row.bill_id}`}>{row.bill_number}</Link> : <span className="muted">Deleted</span>}</td>
                      <td>{row.status ? <StatusPill status={row.status} /> : null}{row.note && <span className={styles.rowSub}>{row.note}</span>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </>
        )}
      </Drawer>

      {form && <PlanForm initial={form} options={options} onClose={() => setForm(null)} onSaved={load} />}
    </div>
  );
}

function PlanForm({ initial, options, onClose, onSaved }: { initial: any; options: Options; onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState<any>(initial);
  const [error, setError] = useState('');
  const set = (field: string, value: unknown) => setForm((current: any) => ({ ...current, [field]: value }));
  const setLine = (index: number, field: string, value: string) =>
    set('line_items', form.line_items.map((line: any, i: number) => (i === index ? { ...line, [field]: value } : line)));
  const locked = form.runs_done > 0;

  const net = form.line_items.reduce((sum: number, line: any) => sum + Number(line.amount || 0), 0);
  const tax = form.line_items.reduce((sum: number, line: any) => {
    const rate = options.tax_rates.find((row) => row.id === line.tax_rate_id);
    return sum + Math.round(Number(line.amount || 0) * Number(rate?.rate || 0)) / 100;
  }, 0);

  const { busy, run } = useSubmit();
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const { id, ...rest } = form;
        await rpc('accounting', 'recurring_bill_save', {
          p_id: id || null,
          p: {
            name: rest.name, vendor_id: rest.vendor_id, vendor_ref: rest.vendor_ref, frequency: rest.frequency,
            start_date: rest.start_date, end_date: rest.end_date, due_days: rest.due_days, currency: rest.currency,
            exchange_rate: rest.exchange_rate, notes: rest.notes, auto_approve: rest.auto_approve, line_items: rest.line_items
          }
        });
        await onSaved();
        toast.success(id ? 'Plan saved' : 'Recurring bill set up', { detail: `${form.name}, every ${(FREQUENCIES[form.frequency] || form.frequency).toLowerCase()}` });
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={form.id ? `Edit ${form.name}` : 'New recurring bill'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required maxLength={120} placeholder="Office rent" value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
          <label>Vendor
            <select required value={form.vendor_id} onChange={(e) => set('vendor_id', e.target.value)}>
              <option value="">Choose a vendor</option>
              {options.vendors.filter((vendor) => vendor.is_active || vendor.id === form.vendor_id).map((vendor) => <option key={vendor.id} value={vendor.id}>{vendor.name}</option>)}
            </select>
          </label>
          <label>Their reference<input maxLength={80} placeholder="Contract or account number" value={form.vendor_ref} onChange={(e) => set('vendor_ref', e.target.value)} /></label>
          <label>Every
            <select disabled={locked} value={form.frequency} onChange={(e) => set('frequency', e.target.value)}>
              {Object.entries(FREQUENCIES).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
            </select>
          </label>
          <label>First bill<input required disabled={locked} type="date" value={form.start_date} onChange={(e) => set('start_date', e.target.value)} /></label>
          <label>Last date<input type="date" min={form.start_date || undefined} value={form.end_date} onChange={(e) => set('end_date', e.target.value)} /></label>
          <label>Due after (days)<input type="number" min="0" max="365" value={form.due_days} onChange={(e) => set('due_days', e.target.value)} /></label>
          <CurrencyFields
            currency={form.currency}
            rate={form.exchange_rate}
            locked={false}
            onChange={(currency, exchange_rate) => setForm((current: any) => ({ ...current, currency, exchange_rate }))}
          />
        </div>
        {locked && <p className="muted small">Bills were already created from this plan, so its first date and how often stay as they are.</p>}
        <div className="lines">
          {form.line_items.map((line: any, index: number) => (
            <div className="line" key={index}>
              <input aria-label="Description" placeholder="Description" maxLength={200} value={line.description} onChange={(e) => setLine(index, 'description', e.target.value)} />
              <select required aria-label="Account" value={line.account_id} onChange={(e) => setLine(index, 'account_id', e.target.value)}>
                <option value="">Choose account</option>
                {options.accounts.filter((account) => account.is_active || account.id === line.account_id).map((account) => <option key={account.id} value={account.id}>{account.code} {account.name}</option>)}
              </select>
              <input required aria-label="Amount" placeholder="Amount" type="number" min="0.01" step="0.01" value={line.amount} onChange={(e) => setLine(index, 'amount', e.target.value)} />
              <select aria-label="Tax" value={line.tax_rate_id || ''} onChange={(e) => setLine(index, 'tax_rate_id', e.target.value)}>
                <option value="">No tax</option>
                {options.tax_rates.filter((rate) => rate.is_active || rate.id === line.tax_rate_id).map((rate) => <option key={rate.id} value={rate.id}>{rate.name}</option>)}
              </select>
              <select aria-label="Cost center" value={line.cost_center_id || ''} onChange={(e) => setLine(index, 'cost_center_id', e.target.value)}>
                <option value="">No center</option>
                {options.cost_centers.filter((center) => center.is_active || center.id === line.cost_center_id).map((center) => <option key={center.id} value={center.id}>{center.code}</option>)}
              </select>
              <button type="button" aria-label="Remove line" disabled={form.line_items.length === 1} onClick={() => set('line_items', form.line_items.filter((_: any, i: number) => i !== index))}>×</button>
            </div>
          ))}
        </div>
        <button type="button" onClick={() => set('line_items', [...form.line_items, blankLine])}>Add line</button>
        <p>Before tax <strong>{money(net, form.currency || undefined)}</strong> · Tax about <strong>{money(tax, form.currency || undefined)}</strong></p>
        <label>Notes on each bill<textarea maxLength={1000} rows={2} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
        <label className="check">
          <input type="checkbox" checked={form.auto_approve} onChange={(e) => set('auto_approve', e.target.checked)} />
          Approve each bill straight away, which posts it to the ledger. Bills over your approval limit stay as drafts.
        </label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} className="primary">Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
