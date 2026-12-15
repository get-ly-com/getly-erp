import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import { api, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import { toast } from '@/components/Toast';

// Pipeline hygiene (6110): open deals that need a clean-up (no activity for too long, no next step, close date passed, no value,
// stuck in a stage) and the share of each salesperson's open deals that are clean. Rules only. One-tap actions use the existing CRM
// endpoints (mark lost, add a task); snooze hides a deal for a while. Owners, admins and accountants only; hides itself until 6110
// is applied or when the person may not see it.

type Flag = 'stale' | 'no_next' | 'close_past' | 'no_value' | 'stuck';
type Owner = {
  user_id: string | null; email: string | null; open_deals: number; flagged: number; clean: number; score: number;
  status: 'good' | 'fair' | 'poor'; value_flagged: number;
};
type Deal = {
  id: string; title: string; owner_id: string | null; owner_email: string | null; stage: string; lost_stage_id: string | null;
  value: number | null; expected_close: string | null; idle_days: number; rot_days: number; days_in_stage: number;
  stage_median_days: number | null; flags: Flag[];
};
type Hygiene = {
  today: string;
  totals: { open_deals: number; flagged: number; clean: number; score: number | null; value_flagged: number; snoozed: number } & Record<Flag, number>;
  owners: Owner[]; deals: Deal[];
};

const BADGE: Record<Owner['status'], string> = { good: 'paid', fair: 'pending', poor: 'failed' };
const dayWord = (n: number) => `${n} day${n === 1 ? '' : 's'}`;
const isoIn = (days: number) => new Date(Date.now() + days * 86400000).toISOString().slice(0, 10);

function why(d: Deal, f: Flag): string {
  switch (f) {
    case 'stale': return `No activity for ${dayWord(d.idle_days)} (limit ${d.rot_days})`;
    case 'no_next': return 'No next step planned';
    case 'close_past': return `Close date ${d.expected_close} has passed`;
    case 'no_value': return 'No value';
    default: return `${dayWord(d.days_in_stage)} in ${d.stage}, typically ${d.stage_median_days}`;
  }
}

export default function PipelineHygiene() {
  const [h, setH] = useState<Hygiene | null>(null);
  const [busy, setBusy] = useState<string | null>(null);
  const [open, setOpen] = useState<{ id: string; mode: 'lost' | 'task' } | null>(null);
  const [text, setText] = useState('');
  const [due, setDue] = useState(isoIn(2));

  const load = useCallback(() => rpc<Hygiene>('analytics', 'pipeline_hygiene').then(setH).catch(() => setH(null)), []);
  useEffect(() => { load(); }, [load]);
  if (!h || h.totals.open_deals === 0) return null;

  const t = h.totals;
  const run = async (id: string, action: () => Promise<unknown>, done: string) => {
    setBusy(id);
    try { await action(); toast.success(done); setOpen(null); setText(''); await load(); }
    catch (e: any) { toast.error(e?.message || 'That did not save'); }
    finally { setBusy(null); }
  };
  const snooze = (d: Deal) => run(d.id, () => rpc('analytics', 'pipeline_hygiene_snooze', { p_deal: d.id, p_days: 7 }), 'Hidden for 7 days');
  const lose = (d: Deal) => run(d.id, () => api.put(`/api/crm/deals/${d.id}`, { stage_id: d.lost_stage_id, lost_reason: text.trim() }), 'Marked lost');
  const task = (d: Deal) => run(d.id, () => api.post('/api/crm/activities', { kind: 'task', subject: text.trim(), due_on: due, deal_id: d.id, owner_id: d.owner_id || undefined }), 'Next step added');

  return (
    <section className="card" id="pipeline-hygiene" aria-labelledby="pipeline-hygiene-title">
      <h2 id="pipeline-hygiene-title" style={{ marginTop: 0 }}><NewTag />Pipeline clean-up</h2>
      <p className="muted" style={{ marginTop: 0 }}>
        <b>{t.score ?? 0}%</b> of your {t.open_deals} open deals are clean. {t.flagged > 0
          ? <>{t.flagged} need attention, worth {money(t.value_flagged)}.</> : 'Nothing needs attention.'}
        {t.snoozed > 0 && <> {t.snoozed} snoozed.</>}
      </p>
      {t.flagged > 0 && (
        <p className="small">
          <b>{t.stale}</b> no activity for too long · <b>{t.no_next}</b> no next step · <b>{t.close_past}</b> close date passed ·{' '}
          <b>{t.no_value}</b> no value · <b>{t.stuck}</b> stuck in a stage
        </p>
      )}
      <div className="table-wrap"><table>
        <thead><tr><th>Salesperson</th><th className="num">Open deals</th><th className="num">Need attention</th><th className="num">Cleanliness</th></tr></thead>
        <tbody>{h.owners.map((o) => (
          <tr key={o.user_id || 'unassigned'}>
            <td><b>{o.user_id ? o.email || 'Former member' : 'Unassigned'}</b></td>
            <td className="num">{o.open_deals}</td>
            <td className="num">{o.flagged}{o.flagged > 0 && <div className="muted small">{money(o.value_flagged)}</div>}</td>
            <td className="num"><span className={`badge ${BADGE[o.status]}`}>{o.score}%</span></td>
          </tr>
        ))}</tbody>
      </table></div>
      {h.deals.length > 0 && (
        <>
          <h3>Fix these first</h3>
          <ul className="stack" style={{ listStyle: 'none', padding: 0 }}>
            {h.deals.map((d) => (
              <li key={d.id} className="stack" style={{ borderTop: '1px solid var(--border, #e4e7ec)', paddingTop: 8 }}>
                <div>
                  <Link href={`/dashboard/crm/deal/${d.id}`}><b>{d.title}</b></Link>{' '}
                  <span className="muted small">{d.stage}{d.value ? ` · ${money(d.value)}` : ''} · {d.owner_id ? d.owner_email || 'Former member' : 'Unassigned'}</span>
                  <ul className="small" style={{ margin: '4px 0' }}>{d.flags.map((f) => <li key={f}>{why(d, f)}</li>)}</ul>
                </div>
                {open?.id === d.id ? (
                  <form className="row" onSubmit={(e) => { e.preventDefault(); if (text.trim()) (open.mode === 'lost' ? lose(d) : task(d)); }}>
                    <input required maxLength={200} autoFocus value={text} onChange={(e) => setText(e.target.value)}
                      aria-label={open.mode === 'lost' ? 'Why was it lost' : 'What is the next step'}
                      placeholder={open.mode === 'lost' ? 'Why was it lost?' : 'Next step, for example Call back'} />
                    {open.mode === 'task' && <input type="date" required value={due} onChange={(e) => setDue(e.target.value)} aria-label="Due date" />}
                    <button disabled={busy === d.id}>{open.mode === 'lost' ? 'Mark lost' : 'Add task'}</button>
                    <button type="button" className="secondary" onClick={() => setOpen(null)}>Cancel</button>
                  </form>
                ) : (
                  <div className="row">
                    <button className="secondary" disabled={busy === d.id} onClick={() => { setText(''); setDue(isoIn(2)); setOpen({ id: d.id, mode: 'task' }); }}>Set next task</button>
                    <button className="secondary" disabled={busy === d.id} onClick={() => snooze(d)}>Snooze 7 days</button>
                    {d.lost_stage_id && <button className="secondary" disabled={busy === d.id} onClick={() => { setText(''); setOpen({ id: d.id, mode: 'lost' }); }}>Mark lost</button>}
                  </div>
                )}
              </li>
            ))}
          </ul>
        </>
      )}
      <p className="muted small">
        Cleanliness is the share of a person&apos;s open deals with none of the five problems. No activity uses each stage&apos;s own limit
        (set in CRM settings, 14 days when blank). Stuck means longer in a stage than the company&apos;s usual stay there (needs 5 past
        deals and at least 7 days). A snoozed deal counts as clean until the snooze ends.
      </p>
    </section>
  );
}
