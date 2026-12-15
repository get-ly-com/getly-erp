import NewTag from '@/components/NewTag';
import { useCallback, useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// Recurring spend audit (5640): supplier bills and expenses that keep coming back on a rhythm (subscriptions, rent,
// services), what each costs in a year, how much it has crept up since it was first seen, and a cancel / keep choice
// per item. A daily check warns the owners if something flagged to cancel is billed again. Owners, admins and
// accountants (same as the CEO view). Hides until 5640 is applied.

type Item = {
  key: string; source: 'bill' | 'expense'; label: string; cadence: string; count: number;
  first_seen: string; last_seen: string; next_expected: string; first_amount: number; last_amount: number; per_year: number;
  since_first_pct: number | null; last_step_pct: number | null; extra_per_year: number; active: boolean; scheduled: boolean;
  decision: 'cancel' | 'keep' | null; note: string | null; decided_at: string | null; still_paying: boolean | null;
};
type View = {
  base: string; months: number; items: Item[];
  summary: { items: number; stopped: number; per_year: number; creeping: number; creep_per_year: number; flagged: number; flagged_per_year: number; still_paying: number };
};

const pct = (n: number | null) => (n == null ? '—' : `${n > 0 ? '+' : ''}${n}%`);

export default function SpendAudit() {
  const [v, setV] = useState<View | null>(null);
  const [busy, setBusy] = useState(false);
  const [showStopped, setShowStopped] = useState(false);
  const [noting, setNoting] = useState<{ key: string; note: string } | null>(null);

  const load = useCallback(() => { rpc<View>('analytics', 'spend_audit').then(setV).catch(() => setV(null)); }, []);
  useEffect(load, [load]);
  if (!v) return null;

  const decide = async (key: string, decision: 'cancel' | 'keep' | 'clear', note?: string) => {
    setBusy(true);
    try {
      setV(await rpc<View>('analytics', 'spend_flag', { p_key: key, p_decision: decision, p_note: note ?? null }));
      toast.success(decision === 'cancel' ? 'Flagged to cancel. We’ll warn you if it’s billed again.' : decision === 'keep' ? 'Marked as keep' : 'Cleared');
      setNoting(null);
    } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
    finally { setBusy(false); }
  };

  const s = v.summary;
  const active = v.items.filter((i) => i.active);
  const stopped = v.items.filter((i) => !i.active);
  const row = (i: Item) => (
    <tr key={i.key} style={i.still_paying ? { background: 'var(--warn-bg, transparent)' } : undefined}>
      <td>
        <b>{i.label}</b>
        <div className="small muted">{i.source === 'bill' ? 'Supplier bills' : 'Expenses'} · {i.count} times since {formatDate(i.first_seen)}{i.scheduled ? ' · set to repeat' : ''}</div>
        {i.note && <div className="small">Note: {i.note}</div>}
        {i.still_paying && <div className="small" style={{ color: 'var(--bad)' }}><b>Billed again on {formatDate(i.last_seen)} after you flagged it to cancel</b></div>}
      </td>
      <td className="small">{i.cadence}</td>
      <td className="num">{money(i.last_amount, v.base)}</td>
      <td className="num"><b>{money(i.per_year, v.base)}</b></td>
      <td className="small" style={{ color: (i.since_first_pct ?? 0) >= 10 ? 'var(--bad)' : undefined }}>
        {pct(i.since_first_pct)}
        {i.since_first_pct != null && i.since_first_pct !== 0 && <span className="muted"> ({money(i.first_amount, v.base)} first)</span>}
      </td>
      <td className="small">{i.active ? formatDate(i.next_expected) : <span className="muted">Last seen {formatDate(i.last_seen)}</span>}</td>
      <td>
        {noting?.key === i.key ? (
          <span style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
            <input placeholder="Why? (optional)" value={noting.note} onChange={(e) => setNoting({ key: i.key, note: e.target.value })} />
            <button type="button" className="button small primary" disabled={busy} onClick={() => decide(i.key, 'cancel', noting.note)}>Flag to cancel</button>
            <button type="button" className="button small ghost" disabled={busy} onClick={() => setNoting(null)}>Back</button>
          </span>
        ) : i.decision ? (
          <span style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
            <b className="small" style={{ color: i.decision === 'cancel' ? 'var(--bad)' : 'var(--good)' }}>{i.decision === 'cancel' ? 'To cancel' : 'Keep'}</b>
            <button type="button" className="button small ghost" disabled={busy} onClick={() => decide(i.key, 'clear')}>Undo</button>
          </span>
        ) : (
          <span style={{ display: 'flex', gap: 6 }}>
            <button type="button" className="button small" disabled={busy} onClick={() => setNoting({ key: i.key, note: '' })}>Cancel it</button>
            <button type="button" className="button small ghost" disabled={busy} onClick={() => decide(i.key, 'keep')}>Keep</button>
          </span>
        )}
      </td>
    </tr>
  );

  return (
    <div id="spend">
      <Card title={<><NewTag />Repeating costs</>} aside={<span className="muted small">
        {s.items ? `${money(s.per_year, v.base)} a year across ${s.items}` : 'Nothing repeating found yet'}
      </span>}>
        <p className="muted" style={{ marginTop: 0 }}>
          Bills and expenses that come back on a rhythm: subscriptions, rent, services. Looked at over the last {v.months} months. Flag the ones to cancel and we’ll warn you if they’re billed again.
        </p>
        {s.items === 0 && stopped.length === 0 && (
          <p className="muted">We need at least three bills or expenses from the same supplier or with the same description, on a regular rhythm, before we call it a repeating cost.</p>
        )}
        {(s.creeping > 0 || s.flagged > 0) && (
          <p className="small">
            {s.creeping > 0 && <>{s.creeping} {s.creeping === 1 ? 'cost has' : 'costs have'} crept up 10% or more, about {money(s.creep_per_year, v.base)} a year extra. </>}
            {s.flagged > 0 && <>{s.flagged} flagged to cancel would save {money(s.flagged_per_year, v.base)} a year.</>}
          </p>
        )}
        {active.length > 0 && (
          <div className="table-wrap"><table>
            <thead><tr><th>What</th><th>How often</th><th>Latest</th><th>A year</th><th>Since first seen</th><th>Next due</th><th></th></tr></thead>
            <tbody>{active.map(row)}</tbody>
          </table></div>
        )}
        {stopped.length > 0 && (
          <>
            <button type="button" className="ghost small" onClick={() => setShowStopped(!showStopped)}>
              {showStopped ? 'Hide ones that seem to have stopped' : `Seem to have stopped (${stopped.length})`}
            </button>
            {showStopped && (
              <div className="table-wrap"><table>
                <thead><tr><th>What</th><th>How often</th><th>Latest</th><th>A year</th><th>Since first seen</th><th>Next due</th><th></th></tr></thead>
                <tbody>{stopped.map(row)}</tbody>
              </table></div>
            )}
          </>
        )}
      </Card>
    </div>
  );
}
