import { FormEvent, useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import k from '@/styles/accounting.module.css';
import FieldError from '@/components/FieldError';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Leases() {
  return <AppShell><LeasesApp /></AppShell>;
}

type Lease = { id: string; name: string; lessor: string | null; start_date: string; end_date: string; term_months: number;
  payment: number; timing: string; annual_rate: number; liability: number; rou_asset: number; status: string;
  posted: number; due: number; liability_now: number; carrying_rou: number; current_liability: number;
  periods: number; remaining: number; terminated: boolean };
type Modification = { id: string; kind: string; date: string; old_payment: number; new_payment: number | null; old_rate: number;
  new_rate: number | null; old_remaining: number; new_remaining: number | null; liability_before: number; liability_after: number;
  rou_adjustment: number; gain_loss: number; settlement: number; note: string | null };
type Change = { lease: Lease; kind: 'modify' | 'terminate'; date: string; payment: string; months: string; rate: string;
  settlement: string; account: string; note: string };
type Period = { period_no: number; period_end: string; payment_date: string; opening: number; interest: number;
  payment: number; closing: number; depreciation: number; posted: boolean };
type Data = { leases: Lease[]; schedule: Period[]; modifications: Modification[]; cash_accounts: { id: string; name: string }[] };

const BLANK = { name: '', lessor: '', start: today(), months: '36', payment: '', timing: 'advance', rate: '', costs: '0', account: '' };

// Same formula as the database, so the form can show the liability before saving
const presentValue = (payment: number, months: number, rate: number, timing: string) => {
  if (!payment || !months) return 0;
  if (!rate) return payment * months;
  const r = rate / 1200;
  return payment * (1 - (1 + r) ** -months) / r * (timing === 'advance' ? 1 + r : 1);
};

function LeasesApp() {
  const [data, setData] = useState<Data | null>(null);
  const [open, setOpen] = useState('');
  const [form, setForm] = useState<typeof BLANK | null>(null);
  const [through, setThrough] = useState(today());
  const [change, setChange] = useState<Change | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async (id = open) => {
    try {
      setData(await rpc<Data>('accounting', 'lease_overview', { p_lease: id || null }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [open]);

  useEffect(() => { load(); }, []);

  const show = (id: string) => {
    const next = open === id ? '' : id;
    setOpen(next);
    load(next);
  };

  const create = (event: FormEvent) => {
    event.preventDefault();
    if (!form) return;
    return run(async () => {
      try {
        const id = await rpc<string>('accounting', 'create_lease', {
          p_name: form.name, p_lessor: form.lessor, p_start: form.start, p_months: Number(form.months),
          p_payment: Number(form.payment), p_timing: form.timing, p_annual_rate: Number(form.rate || 0),
          p_direct_costs: Number(form.costs || 0), p_pay_account: form.account, p_note: null
        });
        toast.success('Lease recorded', { detail: 'Right-of-use asset and lease liability posted at commencement' });
        setForm(null);
        setOpen(id);
        await load(id);
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const post = () => run(async () => {
    try {
      const n = await rpc<number>('accounting', 'run_leases', { p_through: through });
      toast.success(n ? `${n} lease months posted` : 'Nothing due', { detail: n ? 'Interest, payments and depreciation are in the ledger' : undefined });
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const remove = async (l: Lease) => {
    if (!(await confirmDialog(`Delete ${l.name}? Its commencement entry is reversed.`))) return;
    return run(async () => {
      try {
        await rpc('accounting', 'delete_lease', { p_lease: l.id });
        toast.success('Lease deleted');
        setOpen('');
        await load('');
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const startChange = (l: Lease, kind: 'modify' | 'terminate') => setChange({
    lease: l, kind, date: today(), payment: String(l.payment), months: String(l.remaining), rate: String(Number(l.annual_rate)),
    settlement: '0', account: data?.cash_accounts[0]?.id || '', note: ''
  });

  const saveChange = (event: FormEvent) => {
    event.preventDefault();
    if (!change) return;
    return run(async () => {
      try {
        if (change.kind === 'modify') {
          const result = await rpc<any>('accounting', 'modify_lease', {
            p_lease: change.lease.id, p_date: change.date, p_payment: Number(change.payment), p_remaining_months: Number(change.months),
            p_annual_rate: Number(change.rate || 0), p_note: change.note
          });
          toast.success('Lease remeasured', { detail: `Liability ${money(result.liability_before)} to ${money(result.liability_after)}${Number(result.gain) ? `, ${money(result.gain)} to Gain or Loss` : ''}` });
        } else {
          const result = await rpc<any>('accounting', 'terminate_lease', {
            p_lease: change.lease.id, p_date: change.date, p_settlement: Number(change.settlement || 0),
            p_pay_account: change.account || null, p_note: change.note
          });
          toast.success('Lease terminated', { detail: `${Number(result.gain) >= 0 ? 'Gain' : 'Loss'} of ${money(Math.abs(Number(result.gain)))} to Gain or Loss` });
        }
        const id = change.lease.id;
        setChange(null);
        setOpen(id);
        await load(id);
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  if (!data) {
    return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Leases didn’t load" message={error} onRetry={() => { load(); }} /> : <SkeletonTable rows={4} columns={6} />}</div>;
  }

  const active = data.leases.filter((l) => l.status === 'active');
  const totalLiab = active.reduce((s, l) => s + Number(l.liability_now), 0);
  const currentLiab = active.reduce((s, l) => s + Number(l.current_liability), 0);
  const totalRou = active.reduce((s, l) => s + Number(l.carrying_rou), 0);
  const due = data.leases.reduce((s, l) => s + Number(l.due), 0);
  const dueLeases = data.leases.filter((l) => Number(l.due) > 0);
  const in90 = new Date(Date.now() + 90 * 86400000).toISOString().slice(0, 10);
  const ending = active.filter((l) => l.end_date && l.end_date >= today() && l.end_date <= in90);
  const pv = form ? presentValue(Number(form.payment), Number(form.months), Number(form.rate || 0), form.timing) : 0;

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Leases" line="IFRS 16: each lease is a right-of-use asset and a lease liability, unwound monthly with interest and depreciation.">
        <button className="primary" onClick={() => setForm({ ...BLANK, account: data.cash_accounts[0]?.id || '' })}>Add lease</button>
      </PageHead>

      <ErrorNotice message={error} onRetry={() => { load(); }} />

      {(dueLeases.length > 0 || ending.length > 0) && (
        <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {dueLeases.length > 0 && <li><b>{due}</b> lease {due === 1 ? 'month is' : 'months are'} waiting to post across {dueLeases.length} {dueLeases.length === 1 ? 'lease' : 'leases'}. <button type="button" className="link" disabled={busy} onClick={post}>Post lease months</button></li>}
            {ending.length > 0 && <li><b>{ending.length}</b> {ending.length === 1 ? 'lease ends' : 'leases end'} in the next 90 days: {ending.map((l) => l.name).join(', ')}. Decide whether to renew.</li>}
          </ul>
        </div>
      )}

      <div className="card">
        <p>
          Lease liabilities <strong>{money(totalLiab)}</strong> (current {money(currentLiab)}, non-current {money(totalLiab - currentLiab)})
          {' · '}right-of-use assets <strong>{money(totalRou)}</strong>
          {due > 0 && <> · <strong>{due}</strong> months waiting to post</>}
        </p>
        <div className="report-filters">
          <label>Post months ending on or before<input type="date" max={today()} value={through} onChange={(e) => setThrough(e.target.value)} /></label>
          <button className="small" disabled={busy || data.leases.length === 0} onClick={post}>Post lease months</button>
        </div>
      </div>

      {form && (
        <form className="card" onSubmit={create}>
          <h2>Add a lease</h2>
          <div className="form-grid">
            <label>Name<input required maxLength={120} placeholder="Head office" value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
            <label>Lessor<input maxLength={120} value={form.lessor} onChange={(e) => setForm({ ...form, lessor: e.target.value })} /></label>
            <label>Commencement date<input required type="date" value={form.start} onChange={(e) => setForm({ ...form, start: e.target.value })} /></label>
            <label>Term (months)<input required type="number" min="13" max="600" value={form.months} onChange={(e) => setForm({ ...form, months: e.target.value })} /></label>
            <label>Monthly payment<input required type="number" min="0.01" step="0.01" value={form.payment} onChange={(e) => setForm({ ...form, payment: e.target.value })} /></label>
            <label>Paid
              <select value={form.timing} onChange={(e) => setForm({ ...form, timing: e.target.value })}>
                <option value="advance">At the start of each month</option><option value="arrears">At the end of each month</option>
              </select>
            </label>
            <label>Discount rate (% a year)<input required type="number" min="0" max="50" step="0.01" placeholder="Incremental borrowing rate" value={form.rate} onChange={(e) => setForm({ ...form, rate: e.target.value })} /></label>
            <label>Initial direct costs<input type="number" min="0" step="0.01" value={form.costs} onChange={(e) => setForm({ ...form, costs: e.target.value })} /></label>
            <label>Paid from
              <select required value={form.account} onChange={(e) => setForm({ ...form, account: e.target.value })}>
                <option value="">Choose an account</option>
                {data.cash_accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
              </select>
            </label>
          </div>
          <p className="muted">
            Lease liability {money(Math.round(pv * 100) / 100)} · right-of-use asset {money(Math.round((pv + Number(form.costs || 0)) * 100) / 100)}.
            Use the rate implicit in the lease if you know it, otherwise your incremental borrowing rate. Leases of 12 months or less can be expensed instead.
          </p>
          <div className="form-actions">
            <button type="button" onClick={() => setForm(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Record lease</button>
          </div>
        </form>
      )}

      {change && (
        <form className="card" onSubmit={saveChange}>
          <h2>{change.kind === 'modify' ? 'Modify' : 'Terminate'}: {change.lease.name}</h2>
          <p className="muted">Liability now {money(change.lease.liability_now)} · right-of-use asset {money(change.lease.carrying_rou)} · {change.lease.remaining} months left. Post every month ending on or before the date first.</p>
          <div className="form-grid">
            <label>{change.kind === 'modify' ? 'Effective date' : 'Termination date'}<input required type="date" max={today()} value={change.date} onChange={(e) => setChange({ ...change, date: e.target.value })} /></label>
            {change.kind === 'modify' ? (
              <>
                <label>New monthly payment<input required type="number" min="0.01" step="0.01" value={change.payment} onChange={(e) => setChange({ ...change, payment: e.target.value })} /></label>
                <label>Remaining months<input required type="number" min="1" max="600" value={change.months} onChange={(e) => setChange({ ...change, months: e.target.value })} /></label>
                <label>Revised discount rate (% a year)<input required type="number" min="0" max="50" step="0.01" value={change.rate} onChange={(e) => setChange({ ...change, rate: e.target.value })} /></label>
              </>
            ) : (
              <>
                <label>Termination payment<input type="number" min="0" step="0.01" value={change.settlement} onChange={(e) => setChange({ ...change, settlement: e.target.value })} /></label>
                {Number(change.settlement) > 0 && (
                  <label>Paid from
                    <select required value={change.account} onChange={(e) => setChange({ ...change, account: e.target.value })}>
                      {data.cash_accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
                    </select>
                  </label>
                )}
              </>
            )}
            <label>Note<input maxLength={500} value={change.note} onChange={(e) => setChange({ ...change, note: e.target.value })} /></label>
          </div>
          <p className="muted">
            {change.kind === 'modify'
              ? <>New liability {money(Math.round(presentValue(Number(change.payment), Number(change.months), Number(change.rate || 0), change.lease.timing) * 100) / 100)}. The difference adjusts the right-of-use asset; any decrease beyond its carrying amount goes to Gain or Loss. Unposted months are replaced by a new schedule.</>
              : <>The remaining liability and right-of-use asset are removed. Gain or loss {money(Number(change.lease.liability_now) - Number(change.lease.carrying_rou) - Number(change.settlement || 0))}.</>}
          </p>
          <div className="form-actions">
            <button type="button" onClick={() => setChange(null)}>Cancel</button>
            <button className="primary" disabled={busy}>{change.kind === 'modify' ? 'Remeasure lease' : 'Terminate lease'}</button>
          </div>
        </form>
      )}

      <div className="card table-wrap" aria-live="polite">
        {data.leases.length === 0 ? (
          <EmptyState compact icon="money" title="No leases yet" line="Add office, vehicle or equipment leases longer than 12 months." />
        ) : (
          <table className={k.collapse}>
            <thead><tr><th>Lease</th><th className={k.lo}>Term</th><th className={`num ${k.lo}`}>Payment</th><th className={`num ${k.lo}`}>Rate</th><th className="num">Liability now</th><th className="num">ROU asset now</th><th>Posted</th><th /></tr></thead>
            <tbody>
              {data.leases.map((l) => (
                <tr key={l.id} className={l.status === 'active' ? '' : 'muted'}>
                  <td><button type="button" className="link" onClick={() => show(l.id)}>{l.name}</button>{l.lessor && <span className="muted"> {l.lessor}</span>}</td>
                  <td className={k.lo}>{formatDate(l.start_date)} – {formatDate(l.end_date)}</td>
                  <td className={`num ${k.lo}`}>{money(l.payment)}</td>
                  <td className={`num ${k.lo}`}>{Number(l.annual_rate)}%</td>
                  <td className="num">{money(l.liability_now)}</td>
                  <td className="num">{money(l.carrying_rou)}</td>
                  <td>{l.terminated ? 'Terminated · ' : ''}{l.posted} of {l.periods || l.term_months}{l.due > 0 && <FieldError> · {l.due} due</FieldError>}</td>
                  <td className="num">
                    {l.posted === 0 && <button type="button" className="ghost small" disabled={busy} onClick={() => remove(l)}>Delete</button>}
                    {l.status === 'active' && l.posted > 0 && l.remaining > 0 && (
                      <>
                        <button type="button" className="ghost small" onClick={() => startChange(l, 'modify')}>Modify</button>
                        <button type="button" className="ghost small" onClick={() => startChange(l, 'terminate')}>Terminate</button>
                      </>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      {open && (data.modifications || []).length > 0 && (
        <div className="card table-wrap">
          <h2>Modifications</h2>
          <table>
            <thead><tr><th>Date</th><th>Change</th><th className="num">Liability before</th><th className="num">Liability after</th><th className="num">ROU adjustment</th><th className="num">Gain or loss</th></tr></thead>
            <tbody>
              {data.modifications.map((m) => (
                <tr key={m.id}>
                  <td>{formatDate(m.date)}</td>
                  <td>{m.kind === 'terminate'
                    ? <>Early termination{Number(m.settlement) > 0 && `, paid ${money(m.settlement)}`}</>
                    : <>Payment {money(m.old_payment)} to {money(m.new_payment ?? m.old_payment)}, {m.old_remaining} to {m.new_remaining} months, rate {Number(m.old_rate)}% to {Number(m.new_rate)}%</>}
                    {m.note && <span className="muted"> {m.note}</span>}</td>
                  <td className="num">{money(m.liability_before)}</td>
                  <td className="num">{money(m.liability_after)}</td>
                  <td className="num">{money(m.rou_adjustment)}</td>
                  <td className="num">{money(m.gain_loss)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {open && data.schedule.length > 0 && (
        <div className="card table-wrap">
          <h2>Schedule: {data.leases.find((l) => l.id === open)?.name}</h2>
          <table>
            <thead><tr><th>Month</th><th>Ends</th><th className="num">Opening</th><th className="num">Interest</th><th className="num">Payment</th><th className="num">Closing</th><th className="num">Depreciation</th><th>Status</th></tr></thead>
            <tbody>
              {data.schedule.map((p) => (
                <tr key={p.period_no}>
                  <td>{p.period_no}</td>
                  <td>{formatDate(p.period_end)}</td>
                  <td className="num">{money(p.opening)}</td>
                  <td className="num">{money(p.interest)}</td>
                  <td className="num">{money(p.payment)}</td>
                  <td className="num">{money(p.closing)}</td>
                  <td className="num">{money(p.depreciation)}</td>
                  <td>{p.posted ? 'Posted' : p.period_end <= today() ? 'Due' : ''}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
