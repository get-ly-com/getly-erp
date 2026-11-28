import { useEffect, useMemo, useState } from 'react';
import { qty } from '@/components/MfgKit';
import { formatDate, getBaseCurrency } from '@/lib/api';
import { rpc } from '@/lib/db';
import s from '@/styles/manufacturing.module.css';

// Compares subcontractors for the same kind of work, from this company's own job work.
// Plain counts and sums from mfg.jobwork_vendor_comparison; no scores. Hides itself if the function is missing.

type Row = {
  vendor_id: string; vendor: string; process: string; work_key: string;
  jobs: number; open_jobs: number; overdue_now: number;
  expected_done: number; received_done: number; pieces_back_pct: number | null;
  material_sent: number; material_wasted: number; wastage_pct: number | null; material_with_them: number;
  over_allowance: number; avg_rate: number | null; last_sent: string | null;
};

const rate = (value: number | null) => {
  if (value === null || value === undefined) return '—';
  try {
    return Number(value).toLocaleString(undefined, { style: 'currency', currency: getBaseCurrency(), maximumFractionDigits: 4 });
  } catch {
    return String(value);
  }
};

export default function JobWorkComparison({ reloadKey }: { reloadKey: unknown }) {
  const [rows, setRows] = useState<Row[] | null>(null);
  const [failed, setFailed] = useState(false);
  const [work, setWork] = useState('');

  useEffect(() => {
    let live = true;
    rpc<Row[]>('mfg', 'jobwork_vendor_comparison', { p_process: null })
      .then((data) => { if (live) { setRows(Array.isArray(data) ? data : []); setFailed(false); } })
      .catch(() => { if (live) setFailed(true); });
    return () => { live = false; };
  }, [reloadKey]);

  const works = useMemo(() => {
    const map = new Map<string, { key: string; label: string; count: number }>();
    for (const row of rows || []) {
      const entry = map.get(row.work_key) || { key: row.work_key, label: row.process, count: 0 };
      entry.count += 1;
      map.set(row.work_key, entry);
    }
    // Work done by more than one subcontractor first, since that is where a comparison helps
    return Array.from(map.values()).sort((a, b) => (b.count > 1 ? 1 : 0) - (a.count > 1 ? 1 : 0) || a.label.localeCompare(b.label));
  }, [rows]);

  if (failed || !rows || rows.length === 0) return null;
  const current = works.find((w) => w.key === work) ? work : works[0]?.key;
  const shown = rows.filter((row) => row.work_key === current);

  return (
    <section className="card stack" aria-labelledby="jw-compare">
      <div className="page-head" style={{ margin: 0 }}>
        <div>
          <h2 id="jw-compare" style={{ margin: 0 }}>Compare subcontractors</h2>
          <p className="muted small" style={{ margin: 0 }}>
            From your own job work, cancelled jobs left out. Pieces back and rate count returned and billed jobs; wastage counts material written as wasted against material sent.
          </p>
        </div>
        <label className="small">
          <span className="sr-only">Kind of work</span>
          <select value={current} onChange={(e) => setWork(e.target.value)} aria-label="Kind of work">
            {works.map((w) => <option key={w.key} value={w.key}>{w.label}{w.count > 1 ? ` (${w.count} subcontractors)` : ''}</option>)}
          </select>
        </label>
      </div>
      <div className="table-wrap">
        <table>
          <thead>
            <tr>
              <th>Subcontractor</th>
              <th className="num">Jobs</th>
              <th className="num">Overdue now</th>
              <th className={`num ${s.hideSm}`}>Pieces back</th>
              <th className="num">Wastage</th>
              <th className={`num ${s.hideSm}`}>Material with them</th>
              <th className="num">Rate per piece</th>
              <th className={s.hideSm}>Last sent</th>
            </tr>
          </thead>
          <tbody>
            {shown.map((row) => (
              <tr key={`${row.vendor_id}-${row.work_key}`}>
                <td className="wrap">{row.vendor}</td>
                <td className="num">{row.jobs}{row.open_jobs ? <span className="muted"> · {row.open_jobs} open</span> : ''}</td>
                <td className="num"><span className={row.overdue_now ? s.late : ''}>{row.overdue_now || '—'}</span></td>
                <td className={`num ${s.hideSm}`}>
                  {row.pieces_back_pct === null ? '—' : <>{row.pieces_back_pct}% <span className="muted">({qty(row.received_done)} of {qty(row.expected_done)})</span></>}
                </td>
                <td className="num">
                  {row.wastage_pct === null ? '—' : `${row.wastage_pct}%`}
                  {row.over_allowance ? <span className={s.late}> · {row.over_allowance} over allowance</span> : ''}
                </td>
                <td className={`num ${s.hideSm}`}>{row.material_with_them ? qty(row.material_with_them) : '—'}</td>
                <td className="num">{rate(row.avg_rate)}</td>
                <td className={s.hideSm}>{formatDate(row.last_sent)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </section>
  );
}
