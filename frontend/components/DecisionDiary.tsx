import NewTag from '@/components/NewTag';
import { useCallback, useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// Decision diary (5500): the owner writes down a call, why, what else was on the table, what they expect and how
// sure they are. If they tie it to one of the daily numbers, the number on the day is kept and read again on the
// review date, so the diary can say whether it moved the way they expected. Then they write what they learned.
// Owners, admins and accountants (same as the CEO view). Hides until 5500 is applied.

type Metric = { key: string; label: string; money: boolean; good: 'up' | 'down' | null; now: number | null };
type Entry = {
  id: string; title: string; why: string | null; alternatives: string | null; expect: string | null;
  metric: string | null; direction: 'up' | 'down' | null; expect_pct: number | null; confidence: number | null;
  review_on: string; baseline: number | null; baseline_on: string | null; result: number | null; met: boolean | null;
  status: 'open' | 'due' | 'reviewed' | 'dropped'; outcome: string | null; lesson: string | null;
  created_at: string; now: number | null; by: string | null;
};
type Record_ = { reviewed: number; worked: number; missed: number; open: number; due: number; by_confidence: { confidence: number; n: number; worked: number }[] };
type View = { base: string; metrics: Metric[]; entries: Entry[]; record: Record_ };

const SURE = ['', 'A guess', 'Not sure', 'Fairly sure', 'Sure', 'Certain'];
const inMonths = (n: number) => { const d = new Date(); d.setMonth(d.getMonth() + n); return d.toISOString().slice(0, 10); };
const blank = { title: '', why: '', alternatives: '', expect: '', metric: '', direction: 'up', expect_pct: '', confidence: '3', review_on: inMonths(3) };

export default function DecisionDiary() {
  const [v, setV] = useState<View | null>(null);
  const [adding, setAdding] = useState(false);
  const [form, setForm] = useState({ ...blank });
  const [review, setReview] = useState<{ id: string; outcome: string; lesson: string; worked: '' | 'yes' | 'no' } | null>(null);
  const [showClosed, setShowClosed] = useState(false);
  const [busy, setBusy] = useState(false);

  const load = useCallback(() => { rpc<View>('analytics', 'diary_view').then(setV).catch(() => setV(null)); }, []);
  useEffect(load, [load]);
  if (!v) return null;

  const metric = (k: string | null) => v.metrics.find((m) => m.key === k);
  const show = (k: string | null, n: number | null) => {
    if (n == null) return '—';
    return metric(k)?.money ? money(n, v.base) : String(Math.round(n * 10) / 10);
  };
  const run = async (fn: () => Promise<View>, ok: string, after?: () => void) => {
    setBusy(true);
    try { setV(await fn()); toast.success(ok); after?.(); }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
    finally { setBusy(false); }
  };
  const add = () => run(() => rpc<View>('analytics', 'diary_add', { p: { ...form, metric: form.metric || null } }),
    'Written down. We’ll remind you to look back.', () => { setAdding(false); setForm({ ...blank }); });
  const saveReview = () => review && run(() => rpc<View>('analytics', 'diary_review', {
    p_id: review.id, p_outcome: review.outcome, p_lesson: review.lesson, p_worked: review.worked === '' ? null : review.worked === 'yes'
  }), 'Saved', () => setReview(null));
  const drop = (e: Entry) => run(() => rpc<View>('analytics', 'diary_drop', { p_id: e.id }), 'Dropped');

  const open = v.entries.filter((e) => e.status === 'open' || e.status === 'due');
  const closed = v.entries.filter((e) => e.status === 'reviewed' || e.status === 'dropped');
  const r = v.record;
  const field = (k: keyof typeof blank, label: string, area = false, ph = '') => (
    <label className="stack" style={{ gap: 4 }}>
      <span className="small"><b>{label}</b></span>
      {area
        ? <textarea rows={2} value={form[k]} placeholder={ph} onChange={(e) => setForm({ ...form, [k]: e.target.value })} />
        : <input value={form[k]} placeholder={ph} onChange={(e) => setForm({ ...form, [k]: e.target.value })} />}
    </label>
  );

  return (
    <div id="diary">
      <Card title={<><NewTag />Decision diary</>} aside={<span className="muted small">
        {r.reviewed ? `${r.worked} of ${r.reviewed} looked-back decisions worked` : 'Write down a decision, look back later'}
      </span>}>
        <p className="muted" style={{ marginTop: 0 }}>
          Write down the calls you make and what you expect. On the review date we check the number and ask what you learned.
        </p>

        {!adding && <p><button type="button" className="button primary" onClick={() => setAdding(true)}>Write down a decision</button></p>}
        {adding && (
          <div className="stack" style={{ gap: 10, marginBottom: 12 }}>
            {field('title', 'What did you decide?', false, 'Raise cleaning prices 5% from January')}
            {field('why', 'Why?', true, 'Costs went up 8% and nobody complained last time')}
            {field('alternatives', 'What else was on the table?', true, 'Cut hours, or keep prices and accept the margin')}
            {field('expect', 'What do you expect to happen?', true, 'Sales hold, profit goes up')}
            <div style={{ display: 'flex', gap: 12, flexWrap: 'wrap', alignItems: 'flex-end' }}>
              <label className="stack" style={{ gap: 4 }}>
                <span className="small"><b>Check it against</b></span>
                <select value={form.metric} onChange={(e) => {
                  const m = metric(e.target.value);
                  setForm({ ...form, metric: e.target.value, direction: m?.good ?? form.direction });
                }}>
                  <option value="">No number, I’ll judge it myself</option>
                  {v.metrics.map((m) => <option key={m.key} value={m.key} disabled={m.now == null}>
                    {m.label}{m.now != null ? ` (now ${show(m.key, m.now)})` : ' (no data yet)'}</option>)}
                </select>
              </label>
              {form.metric && (
                <>
                  <label className="stack" style={{ gap: 4 }}>
                    <span className="small"><b>Should go</b></span>
                    <select value={form.direction} onChange={(e) => setForm({ ...form, direction: e.target.value })}>
                      <option value="up">Up</option><option value="down">Down</option>
                    </select>
                  </label>
                  <label className="stack" style={{ gap: 4 }}>
                    <span className="small"><b>By at least</b></span>
                    <span><input type="number" min={0} max={1000} style={{ width: 80 }} value={form.expect_pct}
                      onChange={(e) => setForm({ ...form, expect_pct: e.target.value })} /> %</span>
                  </label>
                </>
              )}
              <label className="stack" style={{ gap: 4 }}>
                <span className="small"><b>How sure are you?</b></span>
                <select value={form.confidence} onChange={(e) => setForm({ ...form, confidence: e.target.value })}>
                  {[1, 2, 3, 4, 5].map((n) => <option key={n} value={n}>{SURE[n]}</option>)}
                </select>
              </label>
              <label className="stack" style={{ gap: 4 }}>
                <span className="small"><b>Look back on</b></span>
                <input type="date" value={form.review_on} onChange={(e) => setForm({ ...form, review_on: e.target.value })} />
              </label>
            </div>
            <p style={{ display: 'flex', gap: 8 }}>
              <button type="button" className="button primary" disabled={busy || form.title.trim().length < 3} onClick={add}>Save</button>
              <button type="button" className="button ghost" disabled={busy} onClick={() => setAdding(false)}>Cancel</button>
            </p>
          </div>
        )}

        {open.length === 0 && !adding && <p className="muted">No open decisions.</p>}
        {open.map((e) => {
          const m = metric(e.metric);
          return (
            <div key={e.id} className="card" style={{ marginBottom: 8, borderColor: e.status === 'due' ? 'var(--warn)' : undefined }}>
              <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
                <b>{e.title}</b>
                <span className="small muted">{e.status === 'due' ? 'Time to look back' : `Look back ${formatDate(e.review_on)}`}</span>
              </div>
              {e.why && <div className="small">Why: {e.why}</div>}
              {e.expect && <div className="small">Expect: {e.expect}</div>}
              {m && (
                <div className="small muted">
                  {m.label} should go {e.direction}{e.expect_pct ? ` by ${e.expect_pct}%` : ''}: was {show(e.metric, e.baseline)}
                  {e.status === 'due' ? `, now ${show(e.metric, e.result)}` : e.now != null ? `, today ${show(e.metric, e.now)}` : ''}
                  {e.status === 'due' && e.met != null && <b style={{ color: e.met ? 'var(--good)' : 'var(--bad)' }}> · {e.met ? 'moved as expected' : 'didn’t move as expected'}</b>}
                </div>
              )}
              {review?.id === e.id ? (
                <div className="stack" style={{ gap: 6, marginTop: 8 }}>
                  <textarea rows={2} placeholder="What happened?" value={review.outcome} onChange={(x) => setReview({ ...review, outcome: x.target.value })} />
                  <textarea rows={2} placeholder="What would you do differently?" value={review.lesson} onChange={(x) => setReview({ ...review, lesson: x.target.value })} />
                  {!m && (
                    <select value={review.worked} onChange={(x) => setReview({ ...review, worked: x.target.value as any })}>
                      <option value="">Did it work?</option><option value="yes">Yes, it worked</option><option value="no">No, it didn’t</option>
                    </select>
                  )}
                  <p style={{ display: 'flex', gap: 8 }}>
                    <button type="button" className="button primary small" disabled={busy} onClick={saveReview}>Save</button>
                    <button type="button" className="button ghost small" disabled={busy} onClick={() => setReview(null)}>Cancel</button>
                  </p>
                </div>
              ) : (
                <p style={{ display: 'flex', gap: 8, margin: '6px 0 0' }}>
                  <button type="button" className="button small" disabled={busy} onClick={() => setReview({ id: e.id, outcome: '', lesson: '', worked: '' })}>Look back now</button>
                  <button type="button" className="button small ghost" disabled={busy} onClick={() => drop(e)}>Drop</button>
                </p>
              )}
            </div>
          );
        })}

        {r.by_confidence.length > 0 && (
          <p className="small muted">How often you were right: {r.by_confidence.map((c) => `${SURE[c.confidence]} ${c.worked} of ${c.n}`).join(' · ')}</p>
        )}
        {closed.length > 0 && (
          <>
            <button type="button" className="ghost small" onClick={() => setShowClosed(!showClosed)}>
              {showClosed ? 'Hide past decisions' : `Past decisions (${closed.length})`}
            </button>
            {showClosed && (
              <div className="table-wrap"><table>
                <thead><tr><th>Decision</th><th>Made</th><th>Result</th><th>Lesson</th></tr></thead>
                <tbody>{closed.map((e) => (
                  <tr key={e.id}>
                    <td>{e.title}</td>
                    <td className="small">{formatDate(e.created_at)}</td>
                    <td className="small">{e.status === 'dropped' ? 'Dropped' : e.met == null ? '—' : e.met ? 'Worked' : 'Didn’t work'}
                      {e.metric && e.baseline != null && e.result != null ? <span className="muted"> ({show(e.metric, e.baseline)} → {show(e.metric, e.result)})</span> : null}</td>
                    <td className="small">{e.lesson || <span className="muted">—</span>}</td>
                  </tr>
                ))}</tbody>
              </table></div>
            )}
          </>
        )}
      </Card>
    </div>
  );
}
