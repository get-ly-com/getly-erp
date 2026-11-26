import { FormEvent, useEffect, useState, KeyboardEvent } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AccountingNav from '@/components/AccountingNav';
import { PageHead, StatusPill, Facts, rowOpener, styles } from '@/components/AccountingKit';
import Segmented from '@/components/ui/Segmented';
import Drawer from '@/components/Drawer';
import Link from 'next/link';
import AppShell, { useAccount } from '@/components/AppShell';
import CurrencyFields from '@/components/CurrencyFields';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, money, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

const blankLine = { description: '', quantity: '1', unit_price: '', tax_rate_id: '' };
const FREQUENCIES: Record<string, string> = { monthly: 'Month', quarterly: 'Quarter', yearly: 'Year' };
const blankPlan = {
  name: '', customer_id: '', frequency: 'monthly', start_date: '', end_date: '', due_days: '30',
  currency: '', exchange_rate: '1', cost_center_id: '', auto_send: false, line_items: [blankLine]
};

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

export default function Recurring() {
  return <AppShell><RecurringApp /></AppShell>;
}

function RecurringApp() {
  const [open, setOpen] = useState<any | null>(null);
  const [plans, setPlans] = useState<any[]>([]);
  const [customers, setCustomers] = useState<any[]>([]);
  const [taxRates, setTaxRates] = useState<any[]>([]);
  const [costCenters, setCostCenters] = useState<any[]>([]);
  const [through, setThrough] = useState(today());
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [form, setForm] = useState<any>(null);
  const [show, setShow] = useState<'all' | 'active' | 'paused'>('all');
  const [q, setQ] = useState('');
  const canEdit = useAccount()?.canEdit;
  const newPlan = () => setForm({ ...blankPlan, start_date: today() });

  const load = async () => {
    try {
      const [planRows, customerRows, rateRows, centerRows] = await Promise.all([
        api.get('/api/accounting/recurring'),
        api.get('/api/accounting/customers'),
        api.get('/api/accounting/tax-rates'),
        api.get('/api/accounting/cost-centers')
      ]);
      setPlans(planRows);
      setCustomers(customerRows);
      setTaxRates(rateRows);
      setCostCenters(centerRows);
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

  const activeCount = plans.filter((plan) => plan.is_active).length;
  const ended = plans.filter((plan) => plan.is_active && plan.end_date && plan.end_date < today());
  const needle = q.trim().toLowerCase();
  const shown = plans.filter((plan) => (show === 'all' || (show === 'active') === !!plan.is_active)
    && (!needle || `${plan.name} ${plan.customer?.name || ''}`.toLowerCase().includes(needle)));

  const { busy, run: once } = useSubmit();
  const generate = () => once(async () => {
    try {
      const created = await api.post('/api/accounting/recurring/run', { through });
      await load();
      if (created) toast.success('Invoices created', { detail: `${created} ${created === 1 ? 'invoice is' : 'invoices are'} ready under Invoices` });
      else toast.info('Nothing is due yet', { detail: `No plan has an invoice due through ${formatDate(through)}` });
    } catch (err: any) {
      setError(err.message);
    }
  });

  const setActive = (plan: any, is_active: boolean): Promise<void> => once(async () => {
    try {
      await api.put(`/api/accounting/recurring/${plan.id}/active`, { is_active });
      await load();
      toast.success(is_active ? 'Plan resumed' : 'Plan paused', {
        detail: is_active ? `${plan.name} creates invoices again` : `${plan.name} won't create invoices until you resume it`,
        action: { label: 'Undo', onClick: () => { setActive(plan, !is_active); } }
      });
    } catch (err: any) {
      setError(err.message);
    }
  });

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Recurring invoices" line="Invoices are created when you run this. Plans set to send straight away also run by themselves each morning and email the customer.">
        <button className="primary" onClick={newPlan}>New recurring invoice</button>
      </PageHead>

      <Drawer open={!!open} title={open?.name || ''} subtitle={open?.customer?.name} onClose={() => setOpen(null)}
        footer={open && <Link className="button" href="/dashboard/accounting">Go to invoices</Link>}>
        {open && (
          <Facts items={[['Customer', open.customer?.name || '—'], ['Every', FREQUENCIES[open.frequency] || open.frequency], ['From', formatDate(open.start_date)],
            ['Until', open.end_date ? formatDate(open.end_date) : 'No end date'], ['Invoices created', open.runs_done], ['Status', <StatusPill key="s" status={open.is_active ? 'active' : 'paused'} />]]} />
        )}
      </Drawer>
      {!loading && <p className="sr-only" role="status" aria-live="polite">{`${plans.length} ${plans.length === 1 ? 'recurring invoice' : 'recurring invoices'}`}</p>}
      <ErrorNotice title="Recurring invoices didn’t load" message={error} onRetry={() => { load(); }} />

      {ended.length > 0 && (
        <div className={`card ${styles.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul><li>{ended.length} active {ended.length === 1 ? 'plan is' : 'plans are'} past {ended.length === 1 ? 'its' : 'their'} last date: {ended.map((plan) => plan.name).join(', ')}. Pause or extend {ended.length === 1 ? 'it' : 'them'}.</li></ul>
        </div>
      )}

      <div className="card">
        <div className="report-filters">
          <label>Create invoices due through<input type="date" value={through} onChange={(e) => setThrough(e.target.value)} /></label>
        </div>
        <div className="form-actions"><button disabled={!through || busy} onClick={generate}>Create due invoices</button></div>
      </div>

      {loading ? <SkeletonTable rows={4} columns={7} /> : plans.length === 0 ? (
        <div className="card">
          <EmptyState icon="clock" title="No recurring invoices yet" line="Set up a retainer or subscription once, and create each month's invoice in one click."
            action={canEdit ? { label: 'New recurring invoice', onClick: newPlan } : undefined} />
        </div>
      ) : (
        <div className="card table-wrap">
          <div className={styles.listBar}>
            <label className={styles.search}><span className="sr-only">Search recurring invoices</span>
              <input type="search" placeholder="Search name or customer" value={q} onChange={(e) => setQ(e.target.value)} />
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
            <thead><tr><th>Name</th><th>Customer</th><th className={styles.lo}>Every</th><th className={styles.lo}>From</th><th className={`num ${styles.lo}`}>Created</th><th>Status</th><th /></tr></thead>
            <tbody>
              {shown.map((plan) => (
                <tr key={plan.id} {...openable(`Open recurring invoice ${plan.name}`, () => setOpen(plan))}>
                  <td className="wrap">{plan.name}</td>
                  <td className="wrap">{plan.customer?.name}</td>
                  <td className={styles.lo}>{FREQUENCIES[plan.frequency] || plan.frequency}</td>
                  <td className={styles.lo}>{formatDate(plan.start_date)}</td>
                  <td className={`num ${styles.lo}`}>{plan.runs_done}</td>
                  <td><StatusPill status={plan.is_active ? 'active' : 'paused'} /></td>
                  <td>
                    <div className="row-actions">
                      <button className="small" onClick={() => setForm({ ...plan, end_date: plan.end_date || '', cost_center_id: plan.cost_center_id || '' })}>Edit</button>
                      <button className="small" disabled={busy} onClick={() => setActive(plan, !plan.is_active)}>{plan.is_active ? 'Pause' : 'Resume'}</button>
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
          )}
        </div>
      )}

      {form && <PlanForm initial={form} customers={customers} taxRates={taxRates} costCenters={costCenters} onClose={() => setForm(null)} onSaved={load} />}
    </div>
  );
}

function PlanForm({ initial, customers, taxRates, costCenters, onClose, onSaved }: { initial: any; customers: any[]; taxRates: any[]; costCenters: any[]; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState<any>(initial);
  const [error, setError] = useState('');
  const set = (field: string, value: unknown) => setForm({ ...form, [field]: value });

  const setLine = (index: number, field: string, value: string) =>
    set('line_items', form.line_items.map((line: any, i: number) => (i === index ? { ...line, [field]: value } : line)));

  const total = form.line_items.reduce((sum: number, line: any) => sum + Number(line.quantity || 0) * Number(line.unit_price || 0), 0);

  const { busy, run } = useSubmit();
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await api.post('/api/accounting/recurring', form);
        await onSaved();
        toast.success(form.id ? 'Plan saved' : 'Recurring invoice set up', { detail: `${form.name}, every ${(FREQUENCIES[form.frequency] || form.frequency).toLowerCase()}` });
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={form.id ? `Edit ${form.name}` : 'New recurring invoice'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
          <label>Customer
            <select required value={form.customer_id} onChange={(e) => set('customer_id', e.target.value)}>
              <option value="">Choose a customer</option>
              {customers.filter((customer) => customer.is_active || customer.id === form.customer_id).map((customer) => (
                <option key={customer.id} value={customer.id}>{customer.name}</option>
              ))}
            </select>
          </label>
          <label>Every
            <select value={form.frequency} onChange={(e) => set('frequency', e.target.value)}>
              <option value="monthly">Month</option>
              <option value="quarterly">Quarter</option>
              <option value="yearly">Year</option>
            </select>
          </label>
          <label>First invoice<input required disabled={form.runs_done > 0} type="date" value={form.start_date} onChange={(e) => set('start_date', e.target.value)} /></label>
          <label>Last date<input type="date" value={form.end_date} onChange={(e) => set('end_date', e.target.value)} /></label>
          <label>Due after (days)<input type="number" min="0" value={form.due_days} onChange={(e) => set('due_days', e.target.value)} /></label>
          <label>Cost center
            <select value={form.cost_center_id} onChange={(e) => set('cost_center_id', e.target.value)}>
              <option value="">None</option>
              {costCenters.filter((center) => center.is_active || center.id === form.cost_center_id).map((center) => (
                <option key={center.id} value={center.id}>{center.code} {center.name}</option>
              ))}
            </select>
          </label>
          <CurrencyFields
            currency={form.currency}
            rate={form.exchange_rate}
            locked={false}
            onChange={(currency, exchange_rate) => setForm((current: any) => ({ ...current, currency, exchange_rate }))}
          />
        </div>
        <div className="lines">
          {form.line_items.map((line: any, index: number) => (
            <div className="line" key={index}>
              <input required aria-label="Description" placeholder="Description" value={line.description} onChange={(e) => setLine(index, 'description', e.target.value)} />
              <input required aria-label="Quantity" type="number" min="0.01" step="0.01" value={line.quantity} onChange={(e) => setLine(index, 'quantity', e.target.value)} />
              <input required aria-label="Unit price" placeholder="Price" type="number" min="0" step="0.01" value={line.unit_price} onChange={(e) => setLine(index, 'unit_price', e.target.value)} />
              <select aria-label="Tax" value={line.tax_rate_id || ''} onChange={(e) => setLine(index, 'tax_rate_id', e.target.value)}>
                <option value="">No tax</option>
                {taxRates.filter((rate) => rate.is_active || rate.id === line.tax_rate_id).map((rate) => <option key={rate.id} value={rate.id}>{rate.name}</option>)}
              </select>
              <button type="button" aria-label="Remove line" disabled={form.line_items.length === 1} onClick={() => set('line_items', form.line_items.filter((_: any, i: number) => i !== index))}>×</button>
            </div>
          ))}
        </div>
        <button type="button" onClick={() => set('line_items', [...form.line_items, blankLine])}>Add line</button>
        <p>Before tax: <strong>{money(total, form.currency || undefined)}</strong></p>
        <label className="check">
          <input type="checkbox" checked={form.auto_send} onChange={(e) => set('auto_send', e.target.checked)} />
          Send invoices straight away: they post to the ledger, are emailed to the customer, and are created each morning by themselves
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
