import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/fixprofit.module.css';
import { TrackItem, isPct, num } from './types';

// Step 4: each planned fix, its approval status, and after the review window the result against the target.
// analytics.fix_check measures what is due and records it in brain.outcomes (it also runs daily at 03:40 UTC).

const STATUS: Record<string, string> = {
  pending: 'Waiting for approval', changes_requested: 'Changes asked', approved: 'Approved', executing: 'Being carried out',
  done: 'Approved, being measured', rejected: 'Rejected', failed: 'Did not run', expired: 'Expired, not decided'
};
const VERDICT: Record<string, [string, string]> = { worked: ['Worked', s.good], partly: ['Partly worked', ''], didnt: ['Did not work', s.bad] };

export default function Track() {
  const [items, setItems] = useState<TrackItem[] | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const load = useCallback(() => rpc<TrackItem[]>('analytics', 'fix_track').then((d) => { setItems(d); setError(''); }).catch((err) => setError(err.message)), []);
  useEffect(() => { load(); }, [load]);

  const check = () => run(async () => {
    try {
      const r = await rpc<{ checked: number }>('analytics', 'fix_check');
      toast.success(r.checked ? `${r.checked} ${r.checked === 1 ? 'result' : 'results'} recorded` : 'Nothing is due for its check yet');
      load();
    } catch (err: any) { toast.error('Could not check', { detail: err.message }); }
  });

  const show = (it: TrackItem, v: number | null) => (v === null || v === undefined ? '-' : isPct(it.metric) ? `${num(v, 1)}%` : money(v, it.currency || 'USD'));

  return (
    <Card title="Track the fixes" aside={<button type="button" className="btn ghost small" disabled={busy} onClick={check}>Check results now</button>}>
      {error && <p className={s.warn}>{error}</p>}
      {items && !items.length && <p className="muted">No fixes planned yet. Pick causes in step 1 and plan them in step 3.</p>}
      {items && items.length > 0 && (
        <div className="table-wrap">
          <table>
            <thead>
              <tr><th>Fix</th><th>Owner</th><th>Status</th><th>Measures</th><th className="num">Before</th><th className="num">Target</th><th className="num">Now / result</th><th>Check on</th></tr>
            </thead>
            <tbody>
              {items.map((it) => {
                const v = it.verdict ? VERDICT[it.verdict] : null;
                return (
                  <tr key={it.id}>
                    <td><Link href="/dashboard/brain">{it.cause_title}</Link><div className="muted small">Due {it.due_on}</div></td>
                    <td>{it.owner || '-'}</td>
                    <td>{STATUS[it.status] || it.status}</td>
                    <td className="small">{it.metric_label}</td>
                    <td className="num">{show(it, it.baseline)}</td>
                    <td className="num">{show(it, it.target)}</td>
                    <td className="num">
                      {it.checked_at ? (
                        <>
                          {show(it, it.actual)}
                          <div className={`small ${v ? v[1] : ''}`}>{v ? v[0] : it.check_note}</div>
                        </>
                      ) : it.so_far !== null ? <>{show(it, it.so_far)}<div className="muted small">so far</div></> : '-'}
                    </td>
                    <td className="small">{it.review_on || (it.status === 'pending' ? `${it.review_days} days after approval` : '-')}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}
      <p className="muted small" style={{ marginTop: 8 }}>Results are compared with the target when the check date comes, and recorded with the idea on the Brain page so it learns what works for you.</p>
    </Card>
  );
}
