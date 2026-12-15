import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

// Staff turnover radar (migration 6160): 12-month leaver rate by department and tenure band, and who shows signs of
// leaving. Owners and admins only; hides itself until 6160 is applied or when the caller isn't allowed to see it.

type Group = { department?: string; band?: string; leavers: number; voluntary: number; avg_headcount: number; rate_pct: number | null; small: boolean };
type Person = {
  id: string; name: string; department: string; job_title: string | null; score: number; level: 'high' | 'watch';
  tenure_months: number; signals: string[]; reasons: string[];
};
type Radar = {
  window_from: string;
  leavers: {
    total: number; voluntary: number; involuntary: number; unknown_reason: number; avg_headcount: number;
    rate_pct: number | null; voluntary_rate_pct: number | null; by_department: Group[]; by_tenure: Group[];
  };
  risk: { people: Person[]; summary: { active: number; with_signals: number; high: number; watch: number } };
};

const rate = (g: Group) => (g.rate_pct == null ? '—' : `${g.rate_pct}%`);

function RateTable({ title, rows, label }: { title: string; rows: Group[]; label: (g: Group) => string }) {
  if (!rows.length) return null;
  return (
    <div className="table-wrap">
      <table>
        <caption className="sr-only">{title}</caption>
        <thead><tr><th>{title}</th><th className="num">Left</th><th className="num">Average team</th><th className="num">Rate</th></tr></thead>
        <tbody>{rows.map((g) => (
          <tr key={label(g)}>
            <td className="wrap">{label(g)}</td>
            <td className="num">{g.leavers}{g.voluntary > 0 && <span className="muted small"> ({g.voluntary} resigned)</span>}</td>
            <td className="num">{g.avg_headcount}</td>
            <td className="num">{rate(g)}{g.small && g.leavers > 0 && <div className="muted small">small team</div>}</td>
          </tr>
        ))}</tbody>
      </table>
    </div>
  );
}

export default function TurnoverRadar() {
  const [r, setR] = useState<Radar | null>(null);
  const [showWatch, setShowWatch] = useState(false);
  useEffect(() => { rpc<Radar>('hr', 'turnover_radar').then(setR).catch(() => setR(null)); }, []);
  if (!r || (r.leavers.avg_headcount === 0 && r.leavers.total === 0)) return null;

  const l = r.leavers;
  const s = r.risk.summary;
  const people = showWatch ? r.risk.people : r.risk.people.filter((p) => p.level === 'high');

  return (
    <section className="card" id="turnover">
      <h3 style={{ marginTop: 0 }}><NewTag />Staff turnover</h3>
      <p className="muted" style={{ marginTop: 0 }}>
        Who left in the last 12 months, where, and who shows signs of leaving next. Contractors are not counted.
      </p>
      <p>
        <b>{l.total}</b> {l.total === 1 ? 'person' : 'people'} left{l.rate_pct != null ? <> · <b>{l.rate_pct}%</b> of an average team of {l.avg_headcount}</> : null}
        {l.total > 0 && <span className="muted small"> · {l.voluntary} resigned, {l.involuntary} let go or contract ended{l.unknown_reason > 0 ? `, ${l.unknown_reason} reason not recorded` : ''}</span>}
      </p>
      {l.total > 0 && (
        <div className="grid two">
          <RateTable title="Department" rows={l.by_department} label={(g) => g.department || ''} />
          <RateTable title="Time with us when they left" rows={l.by_tenure} label={(g) => g.band || ''} />
        </div>
      )}

      <h4>Who might leave</h4>
      <p className="small">
        <b className={s.high > 0 ? 'text-danger' : ''}>{s.high}</b> high · <b>{s.watch}</b> to watch · {s.active} people checked
      </p>
      {people.length === 0 ? (
        <p className="muted">{s.watch > 0 ? 'Nobody shows several signs at once.' : 'Nobody shows a sign of leaving right now.'}</p>
      ) : (
        <div className="table-wrap"><table>
          <thead><tr><th>Person</th><th>Risk</th><th>Why</th></tr></thead>
          <tbody>{people.map((p) => (
            <tr key={p.id}>
              <td className="wrap">{p.name}<span className="muted small"> · {p.job_title || p.department}</span></td>
              <td><b className={p.level === 'high' ? 'text-danger' : ''}>{p.level === 'high' ? 'High' : 'Watch'}</b><span className="muted small"> {p.score}/100</span></td>
              <td className="wrap small">{p.reasons.join('. ')}.</td>
            </tr>
          ))}</tbody>
        </table></div>
      )}
      {s.watch > 0 && (
        <p><button type="button" className="button ghost" onClick={() => setShowWatch(!showWatch)}>
          {showWatch ? 'Show only high risk' : `Also show ${s.watch} to watch`}
        </button></p>
      )}
    </section>
  );
}
