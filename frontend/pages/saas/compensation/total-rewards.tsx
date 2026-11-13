import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import CompNav from '@/components/CompNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Skeleton, { SkeletonText } from '@/components/Skeleton';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

export default function TotalRewards() {
  return <AppShell><Statement /></AppShell>;
}

type Rewards = {
  currency: string; company: string; year: number; as_of: string; share_price: number | null; share_price_date: string | null;
  employee_id: string | null; can_pick: boolean; people: { id: string; name: string; job_title: string | null }[];
  person: { name: string; job_title: string | null; department: string | null; start_date: string | null; grade: string | null;
    pay_type: string | null; amount: number | null; hours_per_week: number | null } | null;
  base_annual: number | null;
  benefits: { plan: string; kind: string; provider: string | null; employer_annual: number; employee_annual: number }[];
  benefits_total: number;
  pay_items: { name: string; category: string; one_off: boolean; monthly: number | null; annual: number }[];
  pay_items_total: number;
  equity: { id: string; kind: string; units: number; strike_price: number | null; grant_date: string; vested_units: number;
    unvested_units: number; status: string; vested_value: number | null; unvested_value: number | null; fully_vested_on: string }[];
  equity_vested: number | null; equity_unvested: number | null;
};

const KIND: Record<string, string> = { options: 'Stock options', rsu: 'RSUs', shares: 'Shares' };
const units = (n: number) => Number(n).toLocaleString();

function Statement() {
  const [employee, setEmployee] = useState<string>('');
  const [data, setData] = useState<Rewards | null>(null);
  const [error, setError] = useState('');
  const [attempt, setAttempt] = useState(0);
  const { query, isReady } = useRouter();

  useEffect(() => {
    if (isReady && typeof query.employee === 'string' && !employee) setEmployee(query.employee);
  }, [isReady]); // eslint-disable-line react-hooks/exhaustive-deps

  useEffect(() => {
    if (!isReady) return;
    if (!employee && typeof query.employee === 'string') return;
    setData(null);
    rpc<Rewards>('comp', 'total_rewards', { p_employee: employee || null })
      .then((d) => { setData(d); setError(''); if (!employee && d.employee_id) setEmployee(d.employee_id); })
      .catch((err) => setError(err.message));
  }, [employee, attempt, isReady]); // eslint-disable-line react-hooks/exhaustive-deps

  if (!data) {
    return <div className="stack"><CompNav />{error ? <ErrorNotice title="Could not load the statement" message={error} onRetry={() => { setError(''); setAttempt((n) => n + 1); }} /> : <div className="card"><Skeleton width={260} height={26} /><SkeletonText lines={6} /></div>}</div>;
  }

  const cur = data.currency;
  const cash = Number(data.base_annual || 0) + Number(data.pay_items_total || 0);
  const total = cash + Number(data.benefits_total || 0) + Number(data.equity_vested || 0);
  const parts = [
    { label: 'Base pay', value: Number(data.base_annual || 0) },
    { label: 'Allowances and bonuses', value: Number(data.pay_items_total || 0) },
    { label: 'Benefits paid by the company', value: Number(data.benefits_total || 0) },
    { label: 'Vested equity', value: Number(data.equity_vested || 0) }
  ];

  return (
    <div className="stack">
      <CompNav />
      <div className="page-head no-print">
        <div>
          <h1>Total rewards</h1>
          <p className="muted">Everything the company puts into someone&apos;s pay: salary, allowances, benefits and equity, on one page.</p>
        </div>
        <div className="row-actions">
          {data.people.length > 1 && (
            <select aria-label="Employee" value={employee} onChange={(e) => setEmployee(e.target.value)}>
              {!employee && <option value="">Pick someone</option>}
              {data.people.map((p) => <option key={p.id} value={p.id}>{p.name}{p.job_title ? ` · ${p.job_title}` : ''}</option>)}
            </select>
          )}
          {data.person && <button onClick={() => window.print()}>Print</button>}
        </div>
      </div>

      <ErrorNotice message={error} />

      {!data.person ? (
        <div className="card">
          <EmptyState icon="money" title={data.people.length ? 'Pick someone' : 'No statement yet'}
            line={data.people.length ? 'Choose an employee above to see their statement.' : 'Your statement shows here once you have an employee record linked to your login.'} />
        </div>
      ) : (
        <div className="card stack" style={{ maxWidth: 860, margin: '0 auto', width: '100%', padding: 32 }}>
          <div style={{ display: 'flex', justifyContent: 'space-between', gap: 16, flexWrap: 'wrap', borderBottom: '1px solid var(--line)', paddingBottom: 16 }}>
            <div>
              <div className="muted small">{data.company}</div>
              <h2 style={{ margin: '4px 0' }}>Total rewards statement {data.year}</h2>
              <div><strong>{data.person.name}</strong>{data.person.job_title && <> · {data.person.job_title}</>}{data.person.department && <> · {data.person.department}</>}</div>
              <div className="muted small">{data.person.start_date && <>With us since {formatDate(data.person.start_date)} · </>}{data.person.grade && <>Grade {data.person.grade} · </>}As of {formatDate(data.as_of)}</div>
            </div>
            <div style={{ textAlign: 'right' }}>
              <div className="muted small">Your total rewards this year</div>
              <div className="stat-value">{money(total, cur)}</div>
              {Number(data.equity_unvested || 0) > 0 && <div className="muted small">plus {money(data.equity_unvested, cur)} in equity still to vest</div>}
            </div>
          </div>

          <div aria-hidden="true">
            {parts.map((p) => (
              <div key={p.label} style={{ display: 'grid', gridTemplateColumns: '1fr 2fr auto', gap: 12, alignItems: 'center', margin: '6px 0' }}>
                <span>{p.label}</span>
                <div style={{ background: 'var(--line)', borderRadius: 4, height: 10 }}>
                  <div style={{ width: `${total > 0 ? (p.value / total) * 100 : 0}%`, background: 'var(--accent)', height: 10, borderRadius: 4 }} />
                </div>
                <strong className="num">{money(p.value, cur)}</strong>
              </div>
            ))}
          </div>

          <p className="sr-only">Breakdown of {money(total, cur)}: {parts.map((p) => `${p.label} ${money(p.value, cur)} (${total > 0 ? Math.round((p.value / total) * 100) : 0}%)`).join(', ')}.</p>

          <section>
            <h3>Cash pay</h3>
            <table>
              <tbody>
                <tr><td>Base pay{data.person.pay_type === 'hourly' && data.person.amount ? ` (${money(data.person.amount, cur)} an hour, ${data.person.hours_per_week || 40} hours a week)` : ''}</td>
                  <td className="num">{money(data.base_annual, cur)}</td></tr>
                {data.pay_items.map((i, n) => (
                  <tr key={n}><td>{i.name} <span className="muted small">{i.one_off ? 'one-off' : `${money(i.monthly, cur)} a month`}</span></td><td className="num">{money(i.annual, cur)}</td></tr>
                ))}
                <tr><td><strong>Total cash this year</strong></td><td className="num"><strong>{money(cash, cur)}</strong></td></tr>
              </tbody>
            </table>
          </section>

          <section>
            <h3>Benefits</h3>
            {data.benefits.length === 0 ? <p className="muted">No benefit plans right now.</p> : (
              <table>
                <thead><tr><th>Plan</th><th className="num">You pay a year</th><th className="num">Company pays a year</th></tr></thead>
                <tbody>
                  {data.benefits.map((b, n) => (
                    <tr key={n}><td>{b.plan}{b.provider && <span className="muted small"> · {b.provider}</span>}</td>
                      <td className="num">{money(b.employee_annual, cur)}</td><td className="num">{money(b.employer_annual, cur)}</td></tr>
                  ))}
                  <tr><td><strong>Company contribution</strong></td><td /><td className="num"><strong>{money(data.benefits_total, cur)}</strong></td></tr>
                </tbody>
              </table>
            )}
          </section>

          <section>
            <h3>Equity</h3>
            {data.equity.length === 0 ? <p className="muted">No equity grants.</p> : (
              <>
                <table>
                  <thead><tr><th>Grant</th><th className="num">Vested</th><th className="num">Still to vest</th><th className="num">Vested value</th><th className="num">Unvested value</th></tr></thead>
                  <tbody>
                    {data.equity.map((g) => (
                      <tr key={g.id}>
                        <td>{KIND[g.kind] || g.kind} · {units(g.units)} granted {formatDate(g.grant_date)}
                          <div className="muted small">{g.status === 'cancelled' ? 'Cancelled' : `Fully vested ${formatDate(g.fully_vested_on)}`}{g.kind === 'options' && g.strike_price !== null ? ` · strike ${money(g.strike_price, cur)}` : ''}</div></td>
                        <td className="num">{units(g.vested_units)}</td>
                        <td className="num">{units(g.status === 'cancelled' ? 0 : g.unvested_units)}</td>
                        <td className="num">{g.vested_value === null ? '—' : money(g.vested_value, cur)}</td>
                        <td className="num">{g.unvested_value === null ? '—' : money(g.unvested_value, cur)}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
                <p className="muted small">
                  {data.share_price === null ? 'Values show once a share price is set on the Equity page.'
                    : `Valued at ${money(data.share_price, cur)} a share${data.share_price_date ? ` (${formatDate(data.share_price_date)})` : ''}. Options are valued at the share price minus the strike price. This is an estimate, not a promise of future value.`}
                </p>
              </>
            )}
          </section>

          <p className="muted small" style={{ borderTop: '1px solid var(--line)', paddingTop: 12, margin: 0 }}>
            Allowances count each month they run in {data.year}. Benefits show the current monthly cost times 12. Questions about your statement? Talk to HR.
          </p>
        </div>
      )}
    </div>
  );
}
