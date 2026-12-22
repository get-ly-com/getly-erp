import Link from 'next/link';
import { FormEvent, Fragment, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import CommissionCheck from '@/components/CommissionCheck';
import CommissionInvoices from '@/components/CommissionInvoices';
import CommissionPay, { Statement, canGoToPayroll } from '@/components/CommissionPay';
import EmptyState from '@/components/EmptyState';
import HrNav from '@/components/HrNav';
import Modal from '@/components/Modal';
import { hr, isoDate, useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money as moneyIn } from '@/lib/api';
import { localDay } from '@/lib/format';
import useSubmit from '@/lib/useSubmit';

export default function Commissions() {
  return <AppShell><CommissionsApp /></AppShell>;
}

const COVERS: Record<string, string> = { all: 'All sales', products: 'All products', services: 'All services', item: 'One product', service: 'One service', field: 'Field jobs', invoices: 'Invoices' };

const monthStart = () => { const d = new Date(); return isoDate(new Date(d.getFullYear(), d.getMonth(), 1)); };
const monthEnd = () => { const d = new Date(); return isoDate(new Date(d.getFullYear(), d.getMonth() + 1, 0)); };

function CommissionsApp() {
  const tenant = useAccount()?.tenantId || '';
  const [from, setFrom] = useState(monthStart());
  const [to, setTo] = useState(monthEnd());
  const { data, error, reload } = useRpc<any>('hr', 'commission_report', { p_from: from, p_to: to });
  const [rule, setRule] = useState<any>(null);
  const [open, setOpen] = useState<string | null>(null);
  const [confirming, setConfirming] = useState(false);
  const [paying, setPaying] = useState(false);
  const { busy, run } = useSubmit();
  const money = (value: number) => moneyIn(value, data?.currency);
  const waiting: Statement[] = (data?.statements || []).filter(canGoToPayroll);
  const staff: any[] = data?.staff || [];
  const hasTargets = staff.some((x: any) => x.target_pct != null);
  const periodOver = to < localDay(new Date());
  const total = staff.reduce((s: number, x: any) => s + Number(x.commission), 0);

  const approve = () => run(async () => {
    try {
      const r = await hr('approve_commissions', { p_from: from, p_to: to, p_users: null });
      toast.success(`${r.statements} ${r.statements === 1 ? 'statement' : 'statements'} ready to pay`, { detail: `${formatDate(from)} to ${formatDate(to)}` });
      if (r.skipped?.length) toast.error('Some people were left out', { detail: `They already have a statement for some of these days: ${r.skipped.join(', ')}` });
      setConfirming(false);
      await reload();
    } catch (err: any) {
      toast.error('Could not lock in commissions', { detail: err.message });
    }
  });
  const paid = (id: string) => run(async () => {
    try {
      await hr('mark_commission_paid', { p_statement: id, p_paid_on: null });
      toast.success('Marked as paid');
      await reload();
    } catch (err: any) {
      toast.error('Could not mark it paid', { detail: err.message });
    }
  });

  return (
    <div className="stack">
      <PageHead title="Commissions" line="Set a percentage per person, product or service. Commission is worked out from shop and till sales, van sales, bookings, invoiced field jobs (credited to the job's technician) and, if you turn it on, invoices.">
        {data?.is_manager && <button className="primary" onClick={() => setRule({})}>Add a rule</button>}
      </PageHead>
      <HrNav />
      {error && <ErrorNotice message={error} onRetry={() => window.location.reload()} />}

      <section className="card" style={{ display: 'flex', gap: 'var(--s-3)', flexWrap: 'wrap', alignItems: 'end' }}>
        <label style={{ maxWidth: 180 }}>From<input type="date" value={from} onChange={(e) => setFrom(e.target.value)} /></label>
        <label style={{ maxWidth: 180 }}>To<input type="date" value={to} onChange={(e) => setTo(e.target.value)} /></label>
        <span className="small">Total commission: <b>{money(total)}</b></span>
        {data?.is_manager && staff.length > 0 && !periodOver && <span className="muted small">This period is not over yet. You can lock it in after {formatDate(to)}.</span>}
        {data?.is_manager && staff.length > 0 && periodOver && (!confirming
          ? <button disabled={busy} onClick={() => setConfirming(true)}>Lock in as payable</button>
          : <><span className="small">Save a payable statement for each person for this period?</span><button className="primary" disabled={busy} onClick={approve}>Yes, lock in</button><button onClick={() => setConfirming(false)}>Cancel</button></>)}
      </section>

      {!data ? <SkeletonTable rows={4} columns={4} /> : (
        <>
          {data.is_manager && data.invoices && <CommissionInvoices setting={data.invoices} onSaved={reload} />}
          {data.is_manager && <CommissionCheck tenant={tenant} />}
          <section className="card">
            <h2 style={{ marginTop: 0 }}>{data.is_manager ? 'Commission by person' : 'Your commission'}</h2>
            {data.staff.length === 0 ? <EmptyState compact icon="hr" title="No commissionable sales in this period" line="Sales rung up in the shop or till, van sales, bookings and invoiced field jobs show here." /> : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Person</th><th className="num">Sales</th>{hasTargets && <th className="num">Target reached</th>}<th className="num">Commission</th><th>Statement</th><th><span className="sr-only">Actions</span></th></tr></thead>
                  <tbody>
                    {data.staff.map((s: any) => (
                      <Fragment key={s.user_id}>
                        <tr>
                          <td>{s.name}</td><td className="num">{money(s.sales)}</td>{hasTargets && <td className="num">{s.target_pct == null ? <span className="muted">No target</span> : `${Number(s.target_pct)}%`}</td>}<td className="num"><b>{money(s.commission)}</b></td>
                          <td>{s.statement ? <span className={`badge ${s.statement.status === 'paid' ? 'paid' : 'due'}`}>{s.statement.status === 'paid' ? `Paid ${formatDate(s.statement.paid_on)}` : `Payable ${money(s.statement.amount)}`}</span> : <span className="muted">Not locked in</span>}</td>
                          <td className="num"><button className="small ghost" onClick={() => setOpen(open === s.user_id ? null : s.user_id)}>{open === s.user_id ? 'Hide' : 'Details'}</button></td>
                        </tr>
                        {open === s.user_id && (
                          <tr><td colSpan={hasTargets ? 6 : 5}>
                            <table>
                              <thead><tr><th>Date</th><th>From</th><th>What</th><th className="num">Sale</th><th className="num">Rate</th><th className="num">Commission</th></tr></thead>
                              <tbody>
                                {s.lines.map((l: any, i: number) => (
                                  <tr key={i}><td>{formatDate(l.date)}</td><td>{l.source} {l.ref}</td><td className="wrap">{l.item}</td><td className="num">{money(l.sale)}</td><td className="num">{l.source === 'Carried over' ? '' : l.rate == null ? <span className="muted">No rule</span> : `${Number(l.rate)}%`}</td><td className="num">{money(l.commission)}</td></tr>
                                ))}
                              </tbody>
                            </table>
                          </td></tr>
                        )}
                      </Fragment>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </section>

          {data.is_manager && (
            <section className="card">
              <h2 style={{ marginTop: 0 }}>Rules</h2>
              <p className="muted small">The most specific rule wins: a person and a product beats a person and all sales, which beats a rule for everyone. Between equal rules, the highest target share reached wins, and its rate covers all of that month's sales.</p>
              {data.rules.length === 0 ? <p className="muted">No rules yet, so nobody earns commission.</p> : (
                <div className="table-wrap">
                  <table>
                    <thead><tr><th>Who</th><th>Covers</th><th>Applies</th><th className="num">Rate</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
                    <tbody>
                      {data.rules.map((r: any) => (
                        <tr key={r.id}>
                          <td>{r.who}</td><td>{COVERS[r.applies_to]}{r.target ? `: ${r.target}` : ''}</td><td>{r.min_target_pct == null ? 'Always' : `From ${Number(r.min_target_pct)}% of target`}</td><td className="num">{Number(r.rate_pct)}%</td>
                          <td><span className={`badge ${r.active ? 'paid' : 'draft'}`}>{r.active ? 'On' : 'Off'}</span></td>
                          <td className="num"><button className="small ghost" onClick={() => setRule(r)}>Edit</button></td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
            </section>
          )}

          {data.statements.length > 0 && (
            <section className="card">
              <div className="section-head">
                <h2 style={{ margin: 0 }}>Payable report</h2>
                {data.can_pay && waiting.length > 0 && <button className="primary" onClick={() => setPaying(true)}>Pay through payroll</button>}
              </div>
              <p className="muted small">Locked-in statements. Pay them through payroll, or pay another way and mark them paid here.</p>
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Person</th><th>Period</th><th className="num">Amount</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
                  <tbody>
                    {data.statements.map((s: any) => (
                      <tr key={s.id}>
                        <td>{s.name}</td><td>{formatDate(s.period_from)} to {formatDate(s.period_to)}</td><td className="num">{money(s.amount)}{s.carried > 0 && <div className="muted small">{money(-s.carried)} carried to the next statement</div>}</td>
                        <td><span className={`badge ${s.status === 'paid' ? 'paid' : 'due'}`}>{s.status === 'paid' ? `Paid ${formatDate(s.paid_on)}` : Number(s.amount) > 0 ? 'Payable' : 'Nothing to pay'}</span>{s.pay_run_id && <> <span className="small">{data.can_pay ? <Link href={`/dashboard/hr/payroll/${s.pay_run_id}`}>Pay run {s.pay_run_number}</Link> : `Pay run ${s.pay_run_number}`}</span></>}</td>
                        <td className="num">{data.is_manager && canGoToPayroll(s) && <button className="small" disabled={busy} onClick={() => paid(s.id)}>Mark paid</button>}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </section>
          )}
        </>
      )}

      {paying && data && <CommissionPay statements={waiting} currency={data.currency} onClose={() => setPaying(false)} />}
      {rule && data && <RuleForm rule={rule} data={data} onClose={() => setRule(null)} onDone={async () => { setRule(null); toast.success('Rule saved'); await reload(); }} />}
    </div>
  );
}

function RuleForm({ rule, data, onClose, onDone }: { rule: any; data: any; onClose: () => void; onDone: () => void }) {
  const [form, setForm] = useState({
    user_id: rule.user_id || '', applies_to: rule.applies_to || 'all', item_id: rule.item_id || '', service_id: rule.service_id || '',
    rate_pct: rule.rate_pct == null ? '' : String(rule.rate_pct),
    min_target_pct: rule.min_target_pct == null ? '' : String(Number(rule.min_target_pct)), active: rule.active ?? true
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  // A database without 8905 would drop the target share and save the rule as one that always applies
  const extended = Boolean(data.invoices);
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await hr('save_commission_rule', { p_id: rule.id || null, p_data: form });
        onDone();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={rule.id ? 'Edit commission rule' : 'Add a commission rule'} onClose={onClose}>
      <form onSubmit={submit}>
        <label>Who
          <select value={form.user_id} onChange={(e) => setForm({ ...form, user_id: e.target.value })}>
            <option value="">Everyone</option>
            {data.team.map((m: any) => <option key={m.id} value={m.id}>{m.name}</option>)}
          </select>
        </label>
        <label>Covers
          <select value={form.applies_to} onChange={(e) => setForm({ ...form, applies_to: e.target.value })}>
            {Object.entries(COVERS).filter(([k]) => extended || k !== 'invoices').map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </label>
        {form.applies_to === 'item' && (
          <label>Product
            <select required value={form.item_id} onChange={(e) => setForm({ ...form, item_id: e.target.value })}>
              <option value="">Choose a product</option>
              {data.items.map((i: any) => <option key={i.id} value={i.id}>{i.name}</option>)}
            </select>
          </label>
        )}
        {form.applies_to === 'service' && (
          <label>Service
            <select required value={form.service_id} onChange={(e) => setForm({ ...form, service_id: e.target.value })}>
              <option value="">Choose a service</option>
              {data.services.map((s: any) => <option key={s.id} value={s.id}>{s.name}</option>)}
            </select>
          </label>
        )}
        <label>Rate (%)<input required type="number" min="0" max="100" step="0.01" value={form.rate_pct} onChange={(e) => setForm({ ...form, rate_pct: e.target.value })} /></label>
        {extended && <>
          <label>Only from this share of the sales target (%)
            <input type="number" min="1" max="1000" step="0.01" placeholder="Always" value={form.min_target_pct} onChange={(e) => setForm({ ...form, min_target_pct: e.target.value })} />
          </label>
          <p className="muted small">Leave it empty to apply always. With 100, the rate starts once paid and forecast sales reach the month's target in CRM &gt; Sales targets, and covers that whole month.</p>
        </>}
        {form.applies_to === 'invoices' && data.invoices?.now === 'off' && <p className="muted small">Invoices do not earn commission yet. Turn that on at the top of the page.</p>}
        <label className="check"><input type="checkbox" checked={form.active} onChange={(e) => setForm({ ...form, active: e.target.checked })} /> On</label>
        {error && <p className="error">{error}</p>}
        <div className="form-actions"><button className="primary" disabled={busy}>Save</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
