import { useEffect, useState } from 'react';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Pay equity gaps (7430): people doing the same role on the same grade and employment type, compared with each
// other. Shows the low, middle and high pay of each peer group of 3 or more, and lists anyone more than 20% away from
// the middle. Only role, grade and employment type are used; no protected attributes. Rules only, no AI.
// Owners, admins and payroll accountants only; hides until 7430 is applied or when the person may not see it.

type Group = {
  role: string; grade: string | null; employment_type: string; people: number;
  low: number; median: number; high: number; spread_pct: number | null; outliers: number;
};
type Outlier = {
  employee_id: string; name: string; role: string; grade: string | null; annual: number;
  median: number; gap_pct: number; peers: number; side: 'below' | 'above';
};
type PayEquity = {
  currency: string; limit_pct: number; groups_count: number; people_count: number; outliers_count: number;
  wide_groups: number; groups: Group[]; outliers: Outlier[]; sentence: string;
};

const SHOWN = 8;

export default function PayEquityGaps() {
  const [pe, setPe] = useState<PayEquity | null>(null);
  const [all, setAll] = useState(false);
  useEffect(() => { rpc<PayEquity>('comp', 'pe7430_pay_equity').then(setPe).catch(() => setPe(null)); }, []);
  if (!pe || pe.groups_count === 0) return null;

  const cur = (v: number) => money(v, pe.currency);
  const outliers = all ? pe.outliers : pe.outliers.slice(0, SHOWN);

  return (
    <section className="card" id="pay-equity" aria-labelledby="pay-equity-title">
      <h2 id="pay-equity-title" style={{ marginTop: 0 }}>Pay gaps in the same role</h2>
      <p className="muted" style={{ marginTop: 0 }}>
        People in the same role, grade and employment type, compared with each other. Groups need 3 or more people.
        Anyone paid more than {pe.limit_pct}% away from the middle of their group is listed to review.
      </p>
      <p className="small">{pe.sentence}</p>

      <div className="table-wrap" style={{ marginBottom: 12 }}><table>
        <thead><tr><th>Role and grade</th><th className="num">People</th><th className="num">Lowest</th><th className="num">Middle</th><th className="num">Highest</th><th className="num">Spread</th><th className="num">To review</th></tr></thead>
        <tbody>{pe.groups.map((g) => (
          <tr key={`${g.role}|${g.grade}|${g.employment_type}`}>
            <td><b>{g.role}</b> <span className="muted small">{g.grade ? `grade ${g.grade}` : 'no grade'}{g.employment_type === 'full_time' ? '' : `, ${g.employment_type.replace(/_/g, ' ')}`}</span></td>
            <td className="num">{g.people}</td>
            <td className="num">{cur(g.low)}</td>
            <td className="num">{cur(g.median)}</td>
            <td className="num">{cur(g.high)}</td>
            <td className="num">{g.spread_pct === null ? '-' : `${g.spread_pct}%`}</td>
            <td className="num">{g.outliers > 0 ? <span className="badge pending">{g.outliers}</span> : <span className="muted">0</span>}</td>
          </tr>
        ))}</tbody>
      </table></div>

      {pe.outliers.length > 0 && (
        <>
          <h3>To review</h3>
          <div className="table-wrap"><table>
            <thead><tr><th>Person</th><th>Role and grade</th><th className="num">Annual pay</th><th className="num">Middle of group</th><th className="num">Gap</th></tr></thead>
            <tbody>{outliers.map((o) => (
              <tr key={o.employee_id}>
                <td><b>{o.name}</b></td>
                <td>{o.role}{o.grade ? <span className="muted small"> · grade {o.grade}</span> : null}</td>
                <td className="num">{cur(o.annual)}</td>
                <td className="num">{cur(o.median)}</td>
                <td className="num"><span className={o.side === 'below' ? 'text-danger' : ''}>{o.gap_pct > 0 ? '+' : ''}{o.gap_pct}%</span></td>
              </tr>
            ))}</tbody>
          </table></div>
          {pe.outliers.length > SHOWN && (
            <p className="small"><button type="button" className="btn" onClick={() => setAll(!all)}>{all ? 'Show fewer' : `Show all ${pe.outliers.length}`}</button></p>
          )}
        </>
      )}
      <p className="muted small">
        Only role, grade and employment type are compared. Part-time people are never compared with full-time people. Groups of
        1 or 2 are skipped. Nothing is changed here; this is for review.
      </p>
    </section>
  );
}
