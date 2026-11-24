import { useEffect, useState } from 'react';
import Link from 'next/link';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import Icon from '@/components/Icon';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// People reports for HR (hr.people_report, migration 882). Any cut of fewer than 5 people is hidden on the server,
// so nobody can be picked out of a department, tenure band or gender group.
export default function PeopleReports() {
  return <AppShell><ReportsApp /></AppShell>;
}

const monthShort = (iso: string) => new Date(`${String(iso).slice(0, 7)}-01T00:00:00`).toLocaleDateString(undefined, { month: 'short', year: '2-digit' });
const num = (v: any) => Number(v) || 0;
const pct = (v: any) => (v === null || v === undefined ? '—' : `${Number(v).toFixed(1).replace(/\.0$/, '')}%`);
const BAND: Record<string, { label: string; badge: string }> = {
  none: { label: 'Below 51', badge: 'approved' },
  chat: { label: 'Informal chat', badge: 'pending' },
  review: { label: 'Review', badge: 'waiting' },
  formal: { label: 'Formal review', badge: 'overdue' },
};

function Bars({ rows, total }: { rows: { label: string; count: number | null; suppressed?: boolean; extra?: string }[]; total?: number }) {
  const max = Math.max(1, ...rows.map((r) => num(r.count)));
  return (
    <div style={{ display: 'grid', gap: 8 }}>
      {rows.map((r) => (
        <div key={r.label} style={{ display: 'grid', gridTemplateColumns: 'minmax(110px, 38%) 1fr auto', gap: 10, alignItems: 'center' }}
          title={r.suppressed ? `${r.label}: fewer than 5 people, hidden` : `${r.label}: ${r.count}${total ? ` (${Math.round((num(r.count) * 100) / total)}%)` : ''}`}>
          <span className="small" style={{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>{r.label}</span>
          <div style={{ height: 10, background: 'var(--sunken)', borderRadius: 4 }} aria-hidden>
            {!r.suppressed && <div style={{ width: `${(num(r.count) / max) * 100}%`, height: '100%', background: 'var(--text)', opacity: 0.78, borderRadius: 4 }} />}
          </div>
          <span className="small" style={{ minWidth: 64, textAlign: 'right' }}>{r.suppressed ? <span className="muted">Hidden</span> : <>{r.count}{r.extra ? <span className="muted"> {r.extra}</span> : null}</>}</span>
        </div>
      ))}
    </div>
  );
}

function ReportsApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [months, setMonths] = useState(12);

  const load = async (m = months) => {
    try {
      setData(await rpc('hr', 'people_report', { p_months: m }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const head = (
    <div className="page-head">
      <div>
        <h1>People reports</h1>
        <p className="muted">Headcount, turnover, absence and pay equality. Groups of fewer than 5 people are hidden.</p>
      </div>
      <div className="row-actions">
        <select aria-label="Period" value={months} style={{ width: 'auto' }} onChange={(e) => { const m = Number(e.target.value); setMonths(m); load(m); }}>
          <option value={6}>Last 6 months</option>
          <option value={12}>Last 12 months</option>
          <option value={24}>Last 24 months</option>
          <option value={36}>Last 36 months</option>
        </select>
      </div>
    </div>
  );

  if (!data) return <div className="stack"><HrNav />{head}{error ? <ErrorNotice title="People reports didn’t load" message={error} onRetry={() => load()} /> : <><SkeletonStats count={4} /><SkeletonTable rows={6} columns={4} /></>}</div>;

  const trend: any[] = data.trend || [];
  const maxHead = Math.max(1, ...trend.map((t) => num(t.headcount)));
  const abs = data.absence || {};
  const gap = data.pay_gap;
  const genderTotal = (data.gender || []).reduce((t: number, g: any) => t + num(g.count), 0);

  return (
    <div className="stack">
      <HrNav />
      {head}
      {error && <ErrorNotice message={error} onRetry={() => load()} />}

      <div className="stats">
        <div className="card"><div className="stat-label">Headcount</div><div className="stat-value">{data.headcount}</div><div className="muted">People here today</div></div>
        <div className="card"><div className="stat-label">Joiners and leavers</div><div className="stat-value">{data.joiners_12m} / {data.leavers_12m}</div><div className="muted">In the last 12 months</div></div>
        <div className="card"><div className="stat-label">Turnover</div><div className="stat-value">{pct(data.turnover_12m)}</div><div className="muted">Leavers over average headcount of {num(data.average_headcount_12m)}</div></div>
        <div className="card"><div className="stat-label">Absence rate</div><div className="stat-value">{pct(abs.rate)}</div><div className="muted">{num(abs.days_lost)} days lost to sickness in 52 weeks</div></div>
      </div>

      <div className="card">
        <h2>Headcount by month</h2>
        <p className="muted small" style={{ marginTop: 0 }}>People on the books at each month end, with joiners and leavers in the month.</p>
        {trend.length === 0 ? <EmptyState compact icon="team" title="No one on the books yet" /> : (
          <>
            <div role="img" aria-label="Headcount by month" style={{ display: 'flex', alignItems: 'flex-end', gap: 4, height: 140, marginTop: 12, overflowX: 'auto' }}>
              {trend.map((t) => (
                <div key={t.month} title={`${monthShort(t.month)}: ${t.headcount} people, ${t.joiners} joined, ${t.leavers} left`}
                  style={{ flex: '1 0 18px', display: 'flex', flexDirection: 'column', alignItems: 'center', justifyContent: 'flex-end', height: '100%' }}>
                  <div style={{ width: '70%', maxWidth: 28, height: `${(num(t.headcount) / maxHead) * 100}%`, minHeight: num(t.headcount) ? 2 : 0, background: 'var(--text)', opacity: 0.78, borderRadius: '4px 4px 0 0' }} />
                </div>
              ))}
            </div>
            <div className="table-wrap" style={{ marginTop: 12 }}>
              <table>
                <thead><tr><th>Month</th><th className="num">Headcount</th><th className="num">Joined</th><th className="num">Left</th></tr></thead>
                <tbody>
                  {[...trend].reverse().map((t) => (
                    <tr key={t.month}><td>{monthShort(t.month)}</td><td className="num">{t.headcount}</td><td className="num">{t.joiners}</td><td className="num">{t.leavers}</td></tr>
                  ))}
                </tbody>
              </table>
            </div>
          </>
        )}
      </div>

      <div className="grid-2" style={{ display: 'grid', gap: 16, gridTemplateColumns: 'repeat(auto-fit, minmax(300px, 1fr))' }}>
        <div className="card">
          <h2>Departments</h2>
          <p className="muted small" style={{ marginTop: 0 }}>Headcount today, with leavers and turnover over 12 months.</p>
          {(data.departments || []).length === 0 ? <p className="muted small">No departments yet.</p> : (
            <Bars total={data.headcount} rows={data.departments.map((d: any) => ({ label: d.label, count: d.count, suppressed: d.suppressed,
              extra: d.suppressed ? undefined : `${d.leavers} left, ${pct(d.turnover)}` }))} />
          )}
        </div>
        <div className="card">
          <h2>Length of service</h2>
          <p className="muted small" style={{ marginTop: 0 }}>People here today, by time since they started.</p>
          <Bars total={data.headcount} rows={(data.tenure || []).map((t: any) => ({ label: t.label, count: t.count, suppressed: t.suppressed }))} />
        </div>
      </div>

      <div className="card">
        <h2>Sickness absence</h2>
        <p className="muted small" style={{ marginTop: 0 }}>
          {formatDate(abs.from)} to {formatDate(abs.to)}. {num(abs.spells)} {num(abs.spells) === 1 ? 'spell' : 'spells'}, {num(abs.days_lost)} days lost out of {num(abs.available_days)} working days.
          {' '}Counted leave types: {(data.absence_types || []).length ? data.absence_types.map((t: any) => t.name).join(', ') : 'none found. Name a leave type with “sick” in it to count it'}.
        </p>
        <h3 style={{ marginBottom: 4 }}>Bradford factor</h3>
        <p className="muted small" style={{ marginTop: 0 }}>Spells × spells × days over 52 weeks. Short, frequent absences score highest. Use it as a prompt for a conversation, not a verdict, and check for disability, pregnancy or other protected reasons first.</p>
        {(data.bradford || []).length === 0 ? <EmptyState compact tone="done" icon="leave" title="No sickness absence in the last 52 weeks" /> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Person</th><th className="num">Spells</th><th className="num">Days</th><th className="num">Score</th><th>Band</th></tr></thead>
              <tbody>
                {data.bradford.map((b: any) => (
                  <tr key={b.employee_id}>
                    <td className="wrap"><Link href={`/dashboard/hr/employee/${b.employee_id}`}>{b.name}</Link>{b.job_title && <div className="muted small">{b.job_title}</div>}</td>
                    <td className="num">{b.spells}</td>
                    <td className="num">{num(b.days)}</td>
                    <td className="num"><b>{num(b.score)}</b></td>
                    <td><span className={`badge ${BAND[b.band]?.badge}`}>{BAND[b.band]?.label}</span></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </div>

      <div className="grid-2" style={{ display: 'grid', gap: 16, gridTemplateColumns: 'repeat(auto-fit, minmax(300px, 1fr))' }}>
        <div className="card">
          <h2>Gender</h2>
          <p className="muted small" style={{ marginTop: 0 }}>From personal details. {data.gender_on_file} of {data.headcount} people have given a gender.</p>
          <Bars total={genderTotal} rows={(data.gender || []).map((g: any) => ({ label: g.label, count: g.count, suppressed: g.suppressed }))} />
        </div>
        <div className="card">
          <h2>Gender pay gap</h2>
          <p className="muted small" style={{ marginTop: 0 }}>Hourly pay of men and women here today. Salaries are divided by 52 weeks of contracted hours. A positive gap means men are paid more on average.</p>
          {!gap ? (
            <p className="small"><Icon name="info" size={14} /> {data.pay_gap_reason}.</p>
          ) : (
            <>
              <div className="stats" style={{ marginTop: 8 }}>
                <div className="card"><div className="stat-label">Mean gap</div><div className="stat-value">{pct(gap.mean_gap)}</div><div className="muted small">Women {money(gap.mean_women)}, men {money(gap.mean_men)} an hour</div></div>
                <div className="card"><div className="stat-label">Median gap</div><div className="stat-value">{pct(gap.median_gap)}</div><div className="muted small">Women {money(gap.median_women)}, men {money(gap.median_men)} an hour</div></div>
              </div>
              <p className="muted small">Based on {gap.women} women and {gap.men} men with pay on file. People of other genders, or who prefer not to say, are not part of this measure.</p>
              {gap.quartiles ? (
                <div className="table-wrap">
                  <table>
                    <thead><tr><th>Pay quarter</th><th className="num">Women</th><th className="num">Men</th></tr></thead>
                    <tbody>
                      {gap.quartiles.map((q: any) => (
                        <tr key={q.quartile}><td>{['Lowest paid', 'Lower middle', 'Upper middle', 'Highest paid'][q.quartile - 1]}</td><td className="num">{pct(q.women_pct)}</td><td className="num">{pct(q.men_pct)}</td></tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              ) : <p className="muted small">Pay quarters show once at least 20 people are included.</p>}
            </>
          )}
        </div>
      </div>
      <p className="muted small">Only owners, admins and HR managers see this page. Ask people to add their gender on My details for the equality figures.</p>
    </div>
  );
}
