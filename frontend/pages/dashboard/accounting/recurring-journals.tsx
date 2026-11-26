import { FormEvent, KeyboardEvent, useEffect, useState } from 'react';
import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import AccountingNav from '@/components/AccountingNav';
import { Amount, Facts, PageHead, StatusPill, rowOpener, styles } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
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
const blankLine = { account_id: '', cost_center_id: '', debit: '', credit: '' };
const blankPlan = { name: '', memo: '', frequency: 'monthly', start_date: '', end_date: '', lines: [blankLine, blankLine] };

type Options = { accounts: any[]; cost_centers: any[] };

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

export default function RecurringJournals() {
  return <AppShell><RecurringJournalsApp /></AppShell>;
}

function RecurringJournalsApp() {
  const [plans, setPlans] = useState<any[]>([]);
  const [options, setOptions] = useState<Options>({ accounts: [], cost_centers: [] });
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
      const data = await rpc<any>('accounting', 'recurring_journal_list');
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
  const post = () => once(async () => {
    try {
      const result = await rpc<any>('accounting', 'run_recurring_journals', { p_through: through });
      await load();
      const problems: any[] = result.problems || [];
      if (result.posted) toast.success('Entries posted', { detail: `${result.posted} ${result.posted === 1 ? 'entry is' : 'entries are'} in the journal. Reverse one there if it was wrong.` });
      else if (!problems.length) toast.info('Nothing is due yet', { detail: `No plan has an entry due through ${formatDate(through)}` });
      if (problems.length) {
        toast.error(`${problems.length} ${problems.length === 1 ? 'plan' : 'plans'} stopped`, { detail: problems.map((row) => `${row.plan}: ${row.message}`).join(' ') });
      }
    } catch (err: any) {
      setError(err.message);
    }
  });

  const setActive = (plan: any, active: boolean): Promise<void> => once(async () => {
    try {
      await rpc('accounting', 'recurring_journal_set_active', { p_id: plan.id, p_active: active });
      await load();
      toast.success(active ? 'Plan resumed' : 'Plan paused', {
        detail: active ? `${plan.name} posts again` : `${plan.name} won't post until you resume it`,
        action: { label: 'Undo', onClick: () => { setActive(plan, !active); } }
      });
    } catch (err: any) {
      setError(err.message);
    }
  });

  const remove = async (plan: any) => {
    if (!(await confirmDialog(`Delete the plan ${plan.name}? Entries it already posted stay in the journal.`))) return;
    once(async () => {
      try {
        await rpc('accounting', 'recurring_plan_delete', { p_kind: 'journal', p_id: plan.id });
        setOpenId('');
        await load();
        toast.success('Plan deleted', { detail: 'Entries it posted are still in the journal.' });
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const accountName = (id: string) => {
    const account = options.accounts.find((row) => row.id === id);
    return account ? `${account.code} ${account.name}` : 'Account';
  };
  const open = plans.find((plan) => plan.id === openId);
  const activeCount = plans.filter((plan) => plan.is_active).length;
  const due = plans.filter((plan) => plan.is_active && plan.next_on && plan.next_on <= today());
  const stopped = plans.filter((plan) => plan.is_active && plan.last_problem);
  const needle = q.trim().toLowerCase();
  const shown = plans.filter((plan) => (show === 'all' || (show === 'active') === !!plan.is_active)
    && (!needle || `${plan.name} ${plan.memo}`.toLowerCase().includes(needle)));
  const editPlan = (plan: any) => setForm({
    ...plan, end_date: plan.end_date || '',
    lines: plan.lines.map((line: any) => ({
      account_id: line.account_id, cost_center_id: line.cost_center_id || '',
      debit: Number(line.debit) ? String(line.debit) : '', credit: Number(line.credit) ? String(line.credit) : ''
    }))
  });

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Recurring journals" line="Accruals, depreciation and other entries that repeat. Entries are posted when you run this, and each one can be reversed in the journal.">
        {canEdit && <button className="primary" onClick={newPlan}>New recurring journal</button>}
      </PageHead>

      <ErrorNotice title="Recurring journals didn't load" message={error} onRetry={() => { load(); }} />
      {!loading && <p className="sr-only" role="status" aria-live="polite">{`${plans.length} ${plans.length === 1 ? 'recurring journal' : 'recurring journals'}`}</p>}

      {(due.length > 0 || stopped.length > 0) && (
        <div className={`card ${styles.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {due.length > 0 && <li>{due.length} {due.length === 1 ? 'plan has an entry' : 'plans have entries'} due: {due.map((plan) => plan.name).join(', ')}. Post them below.</li>}
            {stopped.map((plan) => <li key={plan.id}>{plan.name} stopped last time: {plan.last_problem}</li>)}
          </ul>
        </div>
      )}

      {canEdit && plans.length > 0 && (
        <div className="card">
          <div className="report-filters">
            <label>Post entries due through<input type="date" value={through} onChange={(e) => setThrough(e.target.value)} /></label>
          </div>
          <div className="form-actions"><button disabled={!through || busy} onClick={post}>Post due entries</button></div>
        </div>
      )}

      {loading ? <SkeletonTable rows={4} columns={6} /> : plans.length === 0 ? (
        <div className="card">
          <EmptyState icon="clock" title="No recurring journals yet" line="Set up a monthly accrual or depreciation entry once, and post it in one click."
            action={canEdit ? { label: 'New recurring journal', onClick: newPlan } : undefined} />
        </div>
      ) : (
        <div className="card table-wrap">
          <div className={styles.listBar}>
            <label className={styles.search}><span className="sr-only">Search recurring journals</span>
              <input type="search" placeholder="Search name or description" value={q} onChange={(e) => setQ(e.target.value)} />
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
              <thead><tr><th>Name</th><th className={styles.lo}>Every</th><th>Next entry</th><th className="num">Amount</th><th>Status</th><th /></tr></thead>
              <tbody>
                {shown.map((plan) => (
                  <tr key={plan.id} {...openable(`Open recurring journal ${plan.name}`, () => setOpenId(plan.id))}>
                    <td className="wrap">{plan.name}<span className={styles.rowSub}>{plan.last_problem ? `Stopped: ${plan.last_problem}` : plan.memo}</span></td>
                    <td className={styles.lo}>{FREQUENCIES[plan.frequency] || plan.frequency}</td>
                    <td>{plan.next_on ? formatDate(plan.next_on) : 'Finished'}</td>
                    <td className="num"><Amount value={plan.total} /></td>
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

      <Drawer open={!!open} title={open?.name || ''} subtitle={open?.memo} onClose={() => setOpenId('')}
        footer={open && (
          <>
            {canEdit && <button className="danger" disabled={busy} onClick={() => remove(open)}>Delete plan</button>}
            {canEdit && <button onClick={() => { setOpenId(''); editPlan(open); }}>Edit</button>}
            <Link className="button" href="/dashboard/accounting/journal">Go to journal</Link>
          </>
        )}>
        {open && (
          <>
            <Facts items={[
              ['Every', FREQUENCIES[open.frequency] || open.frequency], ['From', formatDate(open.start_date)],
              ['Until', open.end_date ? formatDate(open.end_date) : 'No end date'], ['Next entry', open.next_on ? formatDate(open.next_on) : 'Finished'],
              ['Entries posted', open.runs_done], ['Set up by', open.created_by_name || '—'],
              ['Status', <StatusPill key="s" status={open.is_active ? 'active' : 'paused'} />]
            ]} />
            {open.last_problem && <p className="error">Last run: {open.last_problem}</p>}
            <h3>Lines</h3>
            <table className={styles.mini}>
              <thead><tr><th>Account</th><th className="num">Debit</th><th className="num">Credit</th></tr></thead>
              <tbody>
                {open.lines.map((line: any, index: number) => (
                  <tr key={index}><td className="wrap">{accountName(line.account_id)}</td>
                    <td className="num">{Number(line.debit) ? <Amount value={line.debit} /> : null}</td>
                    <td className="num">{Number(line.credit) ? <Amount value={line.credit} /> : null}</td></tr>
                ))}
              </tbody>
            </table>
            <h3>Recent entries</h3>
            {open.runs.length === 0 ? <p className="muted">None yet.</p> : (
              <table className={styles.mini}>
                <tbody>
                  {open.runs.map((row: any) => (
                    <tr key={row.run_date}><td>{formatDate(row.run_date)}</td><td>{row.entry_number ? `Entry #${row.entry_number}` : <span className="muted">Removed</span>}</td></tr>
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
    set('lines', form.lines.map((line: any, i: number) => (i === index ? { ...line, [field]: value } : line)));
  const locked = form.runs_done > 0;

  const total = (field: 'debit' | 'credit') =>
    form.lines.reduce((sum: number, line: any) => sum + Math.round(Number(line[field] || 0) * 100), 0) / 100;
  const balanced = total('debit') === total('credit') && total('debit') > 0;

  const { busy, run } = useSubmit();
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('accounting', 'recurring_journal_save', {
          p_id: form.id || null,
          p: {
            name: form.name, memo: form.memo, frequency: form.frequency, start_date: form.start_date, end_date: form.end_date,
            lines: form.lines.map((line: any) => ({
              account_id: line.account_id, cost_center_id: line.cost_center_id || '',
              debit: Number(line.debit || 0), credit: Number(line.credit || 0)
            }))
          }
        });
        await onSaved();
        toast.success(form.id ? 'Plan saved' : 'Recurring journal set up', { detail: `${form.name}, ${money(total('debit'))} every ${(FREQUENCIES[form.frequency] || form.frequency).toLowerCase()}` });
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={form.id ? `Edit ${form.name}` : 'New recurring journal'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required maxLength={120} placeholder="Software accrual" value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
          <label>Description on each entry<input required maxLength={200} value={form.memo} onChange={(e) => set('memo', e.target.value)} /></label>
          <label>Every
            <select disabled={locked} value={form.frequency} onChange={(e) => set('frequency', e.target.value)}>
              {Object.entries(FREQUENCIES).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
            </select>
          </label>
          <label>First entry<input required disabled={locked} type="date" value={form.start_date} onChange={(e) => set('start_date', e.target.value)} /></label>
          <label>Last date<input type="date" min={form.start_date || undefined} value={form.end_date} onChange={(e) => set('end_date', e.target.value)} /></label>
        </div>
        <p className="muted small">
          {locked ? 'Entries were already posted from this plan, so its first date and how often stay as they are.' : 'Start on the last day of a month and every entry lands on a month end.'}
        </p>
        <div className="lines">
          {form.lines.map((line: any, index: number) => (
            <div className="journal-line" key={index}>
              <select required aria-label="Account" value={line.account_id} onChange={(e) => setLine(index, 'account_id', e.target.value)}>
                <option value="">Choose account</option>
                {options.accounts.filter((account) => account.is_active || account.id === line.account_id).map((account) => <option key={account.id} value={account.id}>{account.code} {account.name}</option>)}
              </select>
              <select aria-label="Cost center" value={line.cost_center_id} onChange={(e) => setLine(index, 'cost_center_id', e.target.value)}>
                <option value="">No center</option>
                {options.cost_centers.filter((center) => center.is_active || center.id === line.cost_center_id).map((center) => <option key={center.id} value={center.id}>{center.code}</option>)}
              </select>
              <input aria-label="Debit" placeholder="Debit" type="number" min="0" step="0.01" value={line.debit} onChange={(e) => setLine(index, 'debit', e.target.value)} />
              <input aria-label="Credit" placeholder="Credit" type="number" min="0" step="0.01" value={line.credit} onChange={(e) => setLine(index, 'credit', e.target.value)} />
              <button type="button" aria-label="Remove line" disabled={form.lines.length === 2} onClick={() => set('lines', form.lines.filter((_: any, i: number) => i !== index))}>×</button>
            </div>
          ))}
        </div>
        <button type="button" onClick={() => set('lines', [...form.lines, blankLine])}>Add line</button>
        <p>Debits <strong><Amount value={total('debit')} /></strong> · Credits <strong><Amount value={total('credit')} /></strong>{!balanced && total('debit') + total('credit') > 0 && <span className="muted"> · {money(Math.abs(total('debit') - total('credit')))} to balance</span>}</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy || !balanced}>Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
