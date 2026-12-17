import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import ShopNav, { Attention, amount, cents } from '@/components/ShopNav';
import PosSalesReport from '@/components/PosSalesReport';
import DrawerVariance from '@/components/DrawerVariance';
import CashNotBanked from '@/components/CashNotBanked';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';

export default function ShopShifts() {
  return <AppShell><ShiftsApp /></AppShell>;
}

const overShort = (value: any, currency: string) => {
  const n = Number(value || 0);
  if (n === 0) return <span className="badge paid">Balanced</span>;
  return <span className={`badge ${n > 0 ? 'pending' : 'overdue'}`}>{n > 0 ? `${amount(n, currency)} over` : `${amount(-n, currency)} short`}</span>;
};

function ShiftsApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [shifts, setShifts] = useState<any[] | null>(null);
  const [currency, setCurrency] = useState('USD');
  const [error, setError] = useState('');
  const [counted, setCounted] = useState('');
  const [note, setNote] = useState('');
  const [float, setFloat] = useState('100');
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const [list, register] = await Promise.all([rpc('commerce', 'list_shifts'), rpc('commerce', 'register_data')]);
      setShifts(list);
      setCurrency(register.currency);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const current = (shifts || []).find((row) => !row.closed_at);
  const difference = current && counted !== '' ? cents(Number(counted) - Number(current.expected_cash)) : null;

  const close = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      setProblem('');
      try {
        const result = await rpc('commerce', 'close_shift', { p_counted: Number(counted), p_note: note || null });
        const diff = Number(result.over_short);
        toast.success('Register closed', { detail: diff === 0 ? 'The drawer balanced to the cent' : diff > 0 ? `${amount(diff, currency)} over, posted to the books` : `${amount(-diff, currency)} short, posted to the books` });
        setCounted(''); setNote('');
        await load();
      } catch (err: any) {
        setProblem(err.message);
      }
    });
  };

  const open = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      setProblem('');
      try {
        await rpc('commerce', 'open_shift', { p_float: Number(float) || 0, p_register: null });
        toast.success('Register open', { detail: `Starting with ${amount(Number(float) || 0, currency)} in the drawer` });
        await load();
      } catch (err: any) {
        setProblem(err.message);
      }
    });
  };

  const head = (
    <div className="page-head">
      <div>
        <h1>Cash drawer</h1>
        <p className="muted">Open the register with the cash in the drawer, count it again at the end. Any difference is posted to General Expenses.</p>
      </div>
      {current && <Link href="/dashboard/shop/register" className="button primary">Go to register</Link>}
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Shifts didn’t load" message={error} onRetry={load} /></div>;
  if (!shifts) return <div className="stack"><ShopNav />{head}<SkeletonStats count={4} /><SkeletonTable rows={5} columns={6} /></div>;

  const closed = shifts.filter((row) => row.closed_at);
  const offShifts = closed.slice(0, 10).filter((row) => Math.abs(Number(row.over_short || 0)) >= 0.01);
  const openHours = current ? (Date.now() - new Date(current.opened_at).getTime()) / 36e5 : 0;
  return (
    <div className="stack">
      <ShopNav />
      {head}
      <Attention clear="The last ten counts all matched the drawer." items={[
        current && openHours > 14 && { label: `Shift ${current.number} has been open ${Math.floor(openHours)} hours. Count and close it.`, tone: 'warn' },
        offShifts.length > 0 && { label: `${offShifts.length} of the last ${Math.min(10, closed.length)} shifts didn’t match the count (${offShifts.slice(0, 3).map((r) => `shift ${r.number}`).join(', ')})`, tone: 'danger', cta: 'See below' }
      ]} />

      {current ? (
        <>
          <div className="stats">
            <div className="card"><div className="stat-label">Opened with</div><div className="stat-value">{amount(current.opening_float, currency)}</div><span className="muted">{new Date(current.opened_at).toLocaleString()}{current.opened_by ? ` by ${current.opened_by}` : ''}</span></div>
            <div className="card"><div className="stat-label">Cash sales</div><div className="stat-value">{amount(current.cash_in, currency)}</div><span className="muted">{current.sales === 1 ? '1 sale' : `${current.sales} sales`}, {amount(current.sales_total, currency)} in all</span></div>
            <div className="card"><div className="stat-label">Card sales</div><div className="stat-value">{amount(current.card_in, currency)}</div><span className="muted">Recorded by hand, card reader not connected</span></div>
            <div className="card"><div className="stat-label">Should be in the drawer</div><div className="stat-value">{amount(current.expected_cash, currency)}</div><span className="muted">{Number(current.cash_out) > 0 ? `After ${amount(current.cash_out, currency)} cash refunds` : 'No cash refunds'}</span></div>
            {Number(current.tips_cash) + Number(current.tips_card) > 0 && (
              <div className="card"><div className="stat-label">Tips for the team</div><div className="stat-value">{amount(cents(Number(current.tips_cash) + Number(current.tips_card)), currency)}</div><span className="muted">{amount(current.tips_cash, currency)} cash (in the drawer on top of the amount above), {amount(current.tips_card, currency)} card</span></div>
            )}
          </div>
          {canEdit && (
            <form className="card" onSubmit={close} style={{ maxWidth: 560 }}>
              <h3 className={s.title}>Close the register <span className="muted small">Shift {current.number}</span></h3>
              <div className="form-grid">
                <label>Cash you counted ({currency})<input type="number" min="0" step="0.01" required value={counted} onChange={(e) => setCounted(e.target.value)} /></label>
                <label>Note<input maxLength={500} value={note} onChange={(e) => setNote(e.target.value)} placeholder="Optional" /></label>
              </div>
              {difference !== null && <p style={{ margin: '8px 0 0' }}>{overShort(difference, currency)}</p>}
              <ErrorNotice message={problem} />
              <div className="form-actions"><button className="primary" disabled={busy}>Close register</button></div>
            </form>
          )}
        </>
      ) : canEdit ? (
        <form className="card" onSubmit={open} style={{ maxWidth: 480 }}>
          <h3 className={s.title}>The register is closed</h3>
          <div className="form-grid">
            <label>Cash in the drawer ({currency})<input type="number" min="0" max="999999" step="0.01" required value={float} onChange={(e) => setFloat(e.target.value)} /></label>
          </div>
          <ErrorNotice message={problem} />
          <div className="form-actions"><button className="primary" disabled={busy}>Open register</button></div>
        </form>
      ) : <p className="notice">The register is closed.</p>}

      <section className="card">
        <h3 className={s.title}>Past shifts</h3>
        {shifts.filter((row) => row.closed_at).length === 0
          ? <EmptyState compact icon="clock" title="No closed shifts yet" line="Each time you close the register, the count shows up here." />
          : (
            <div className={`table-wrap ${s.hide2} ${s.hide4} ${s.hide5}`}>
              <table>
                <thead><tr><th>Shift</th><th>Closed</th><th className="num">Sales</th><th className="num">Cash</th><th className="num">Card</th><th className="num">Expected</th><th className="num">Counted</th><th>Difference</th></tr></thead>
                <tbody>
                  {shifts.filter((row) => row.closed_at).map((row) => (
                    <tr key={row.id}>
                      <td>{row.number}<div className="muted small">{row.register}</div></td>
                      <td>{new Date(row.closed_at).toLocaleString()}{row.closed_by && <div className="muted small">{row.closed_by}</div>}</td>
                      <td className="num">{row.sales}</td>
                      <td className="num">{amount(cents(Number(row.cash_in) - Number(row.cash_out)), currency)}</td>
                      <td className="num">{amount(cents(Number(row.card_in) - Number(row.card_out)), currency)}</td>
                      <td className="num">{amount(row.expected_cash, currency)}</td>
                      <td className="num">{amount(row.counted_cash, currency)}</td>
                      <td>{overShort(row.over_short, currency)}{row.note && <div className="muted small">{row.note}</div>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
      </section>

      <DrawerVariance tenant={account?.tenantId || ''} />

      {account?.isManager && account.tenantId && <CashNotBanked tenant={account.tenantId} />}
      <PosSalesReport />
    </div>
  );
}
