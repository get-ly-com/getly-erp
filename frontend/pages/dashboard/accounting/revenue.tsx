import { FormEvent, useEffect, useState, KeyboardEvent } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AccountingNav from '@/components/AccountingNav';
import { Amount, PageHead, StatusPill, styles, Facts, rowOpener } from '@/components/AccountingKit';
import Drawer from '@/components/Drawer';
import Link from 'next/link';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { ShareBar } from '@/components/ui/DataViz';
import k from '@/styles/accounting.module.css';
import { toast } from '@/components/Toast';
import { api, formatDate, money, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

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

export default function Revenue() {
  return <AppShell><RevenueApp /></AppShell>;
}

function RevenueApp() {
  const [open, setOpen] = useState<any | null>(null);
  const [schedules, setSchedules] = useState<any[]>([]);
  const [invoices, setInvoices] = useState<any[]>([]);
  const [through, setThrough] = useState(today());
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const canEdit = useAccount()?.canEdit;

  const load = async () => {
    try {
      const [scheduleRows, invoiceRows] = await Promise.all([
        api.get('/api/accounting/revenue'),
        api.get('/api/accounting/invoices')
      ]);
      setSchedules(scheduleRows);
      const taken = new Set(scheduleRows.filter((row: any) => row.status !== 'cancelled').map((row: any) => row.invoice_id));
      setInvoices(invoiceRows.filter((invoice: any) => ['sent', 'partial', 'paid'].includes(invoice.status) && !taken.has(invoice.id)));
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
  const recognize = () => once(async () => {
    try {
      const posted = await api.post('/api/accounting/revenue/run', { through });
      await load();
      if (posted) toast.success('Revenue recognized', { detail: `${posted} ${posted === 1 ? 'month' : 'months'} earned through ${formatDate(through)}` });
      else toast.info('Nothing new to post', { detail: 'Only finished months are earned.' });
    } catch (err: any) {
      setError(err.message);
    }
  });

  const cancel = (schedule: any) => once(async () => {
    if (!(await confirmDialog(`Cancel the schedule for ${schedule.invoice_number}? Whatever is left is earned today.`))) return;
    try {
      await api.post(`/api/accounting/revenue/${schedule.id}/cancel`, {});
      await load();
      toast.success('Schedule cancelled', { detail: `What was left on ${schedule.invoice_number} is earned today` });
    } catch (err: any) {
      setError(err.message);
    }
  });

  const live = schedules.filter((x) => x.status === 'active');
  const behind = live.filter((x) => {
    const end = new Date(x.start_date); end.setMonth(end.getMonth() + Number(x.months || 0));
    return Number(x.deferred) > 0 && end.toISOString().slice(0, 10) <= today();
  });
  const earnedTotal = live.reduce((n, x) => n + Number(x.earned || 0), 0);
  const deferredTotal = live.reduce((n, x) => n + Number(x.deferred || 0), 0);

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Revenue schedules" line="For work delivered over time, such as a yearly subscription. The sale moves to Deferred Revenue, then is earned evenly month by month.">
        {canEdit && <button className="primary" onClick={() => setAdding(true)}>New schedule</button>}
      </PageHead>

      <Drawer open={!!open} title={open?.invoice_number || ''} subtitle={open?.customer_name} onClose={() => setOpen(null)}
        footer={open?.invoice_id && <Link className="button" href={`/dashboard/accounting/invoice/${open.invoice_id}`}>Open invoice</Link>}>
        {open && (
          <Facts items={[['Customer', open.customer_name || '—'], ['From', formatDate(open.start_date)], ['Months', open.months], ['Total', <Amount key="t" value={open.total} />],
            ['Earned', <Amount key="e" value={open.earned} />], ['Deferred', <Amount key="d" value={open.deferred} />], ['Status', <StatusPill key="s" status={open.status} />]]} />
        )}
      </Drawer>
      {!loading && <p className="sr-only" role="status" aria-live="polite">{`${schedules.length} ${schedules.length === 1 ? 'revenue schedule' : 'revenue schedules'}`}</p>}
      <ErrorNotice message={error} onRetry={() => { load(); }} />

      {(behind.length > 0 || invoices.length > 0) && !loading && (
        <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {behind.length > 0 && <li>{behind.length} schedule{behind.length === 1 ? ' has' : 's have'} run its full term but still holds deferred revenue. Recognize revenue through today to post it.</li>}
            {invoices.length > 0 && canEdit && <li>{invoices.length} sent invoice{invoices.length === 1 ? ' has' : 's have'} no schedule. Add one if the work is delivered over time. <button type="button" className="small ghost" onClick={() => setAdding(true)}>New schedule</button></li>}
          </ul>
        </div>
      )}

      {live.length > 0 && (
        <div className="card">
          <ShareBar title="Active schedules: earned vs still deferred" total={earnedTotal + deferredTotal} fmt={(n) => money(n)}
            parts={[{ label: 'Earned', amount: earnedTotal, tone: 'good' }, { label: 'Deferred', amount: deferredTotal, tone: 'accent' }]} />
        </div>
      )}

      <div className="card">
        <div className="report-filters">
          <label>Recognize through<input type="date" value={through} onChange={(e) => setThrough(e.target.value)} /></label>
        </div>
        <div className="form-actions"><button disabled={!through || busy || !canEdit} onClick={recognize}>Recognize revenue</button></div>
      </div>

      {loading ? <SkeletonTable rows={4} columns={8} /> : schedules.length === 0 ? (
        <div className="card">
          <EmptyState icon="clock" title="No revenue schedules yet" line="Spread a yearly or multi-month invoice over the months you deliver the work."
            action={canEdit ? { label: 'New schedule', onClick: () => setAdding(true) } : undefined} />
        </div>
      ) : (
        <div className="card table-wrap">
          <table className={k.collapse}>
            <thead>
              <tr><th>Invoice</th><th>Customer</th><th className={k.lo}>From</th><th className={`num ${k.lo}`}>Months</th><th className={`num ${k.lo}`}>Total</th><th className={`num ${k.lo}`}>Earned</th><th className="num">Deferred</th><th>Status</th><th /></tr>
            </thead>
            <tbody>
              {schedules.map((schedule) => (
                <tr key={schedule.id} {...openable(`Open revenue schedule for ${schedule.invoice_number}`, () => setOpen(schedule))}>
                  <td>{schedule.invoice_number}</td>
                  <td className="wrap">{schedule.customer_name}</td>
                  <td className={k.lo}>{formatDate(schedule.start_date)}</td>
                  <td className={`num ${k.lo}`}>{schedule.months}</td>
                  <td className={`num ${k.lo}`}><Amount value={schedule.total} /></td>
                  <td className={`num ${k.lo}`}><Amount value={schedule.earned} /></td>
                  <td className="num"><Amount value={schedule.deferred} /></td>
                  <td><StatusPill status={schedule.status === 'completed' ? 'completed' : schedule.status} /></td>
                  <td>
                    {schedule.status === 'active' && (
                      <div className="row-actions"><button disabled={busy} className="danger small" onClick={(e) => { e.stopPropagation(); cancel(schedule); }}>Cancel</button></div>
                    )}
                  </td>
                </tr>
              ))}
              <tr className={styles.totalRow}>
                <td colSpan={2}>Total</td>
                <td className={k.lo} colSpan={2} />
                <td className={`num ${k.lo}`}><Amount value={schedules.reduce((sum, row) => sum + Number(row.total || 0), 0)} /></td>
                <td className={`num ${k.lo}`}><Amount value={schedules.reduce((sum, row) => sum + Number(row.earned || 0), 0)} /></td>
                <td className="num"><Amount value={schedules.reduce((sum, row) => sum + Number(row.deferred || 0), 0)} strong /></td>
                <td colSpan={2} />
              </tr>
            </tbody>
          </table>
        </div>
      )}

      {adding && <ScheduleForm invoices={invoices} onClose={() => setAdding(false)} onSaved={load} />}
    </div>
  );
}

function ScheduleForm({ invoices, onClose, onSaved }: { invoices: any[]; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ invoice_id: '', start_date: today(), months: '12' });
  const [error, setError] = useState('');
  const set = (field: string, value: string) => setForm({ ...form, [field]: value });

  const { busy, run } = useSubmit();
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await api.post('/api/accounting/revenue', form);
        await onSaved();
        toast.success('Schedule set up', { detail: `${invoices.find((invoice) => invoice.id === form.invoice_id)?.invoice_number || 'The invoice'} is earned over ${form.months} months` });
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title="New revenue schedule" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Invoice
            <select required value={form.invoice_id} onChange={(e) => set('invoice_id', e.target.value)}>
              <option value="">Choose an invoice</option>
              {invoices.map((invoice) => (
                <option key={invoice.id} value={invoice.id}>{invoice.invoice_number} · {invoice.customer_name}</option>
              ))}
            </select>
          </label>
          <label>First month<input required type="date" value={form.start_date} onChange={(e) => set('start_date', e.target.value)} /></label>
          <label>Months<input required type="number" min="1" value={form.months} onChange={(e) => set('months', e.target.value)} /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} className="primary">Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
