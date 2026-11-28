import { useCallback, useEffect, useMemo, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';

// Learning: each agent's capability level counted from its own record in this company (last 90 days),
// level requests an owner or admin approves, level history with roll back, and reviewed lessons.
// A level only makes an agent eligible for more autonomy; limits are still changed on the limits screen.
// Hidden when brain.agent_levels / planning.lesson_records_list aren't there (migration 1649).

type Evidence = {
  decisions: number; as_is: number; edited: number; rejected: number; worked: number; measured: number;
  tasks_accepted: number; level: number; level_name: string; why: string; next_needs: string[];
};
type HistoryRow = { id: string; level: number; level_name: string; previous_level: number; kind: 'grant' | 'lower' | 'rollback'; note: string | null; by: string | null; at: string };
type LevelAgent = {
  agent: string; family: 'brain' | 'workforce'; name: string; evidence: Evidence; evidence_level: number; granted_level: number;
  granted_name: string; eligible: boolean; above_evidence: boolean;
  pending: { id: string; from_level: number; to_level: number; to_name: string; requested_at: string; note: string | null } | null;
  history: HistoryRow[];
};
type Levels = { role: string; can_decide: boolean; agents: LevelAgent[] };
type LessonRecord = {
  id: string; agent: string; statement: string; source: 'decisions' | 'outcomes' | 'decisions_and_outcomes'; sample: number;
  confidence: 'low' | 'medium' | 'high'; status: 'proposed' | 'approved' | 'active' | 'retired'; version: number;
  history: { version: number; action: string; status: string; note: string | null; by: string | null; at: string }[] | null;
};
type Lessons = { can_decide: boolean; records: LessonRecord[] };

const NAMES = ['Beginner', 'Intermediate', 'Expert', 'Pro', 'Ultra Pro', 'Advanced Autonomous'];
const SOURCE: Record<LessonRecord['source'], string> = { decisions: 'Your decisions', outcomes: 'Measured outcomes', decisions_and_outcomes: 'Decisions and outcomes' };
const KIND: Record<HistoryRow['kind'], string> = { grant: 'Granted', lower: 'Lowered', rollback: 'Rolled back' };
const day = (v: string) => new Date(v).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' });

export default function AgentLearning() {
  const [levels, setLevels] = useState<Levels | null>(null);
  const [lessons, setLessons] = useState<Lessons | null>(null);
  const [hidden, setHidden] = useState(false);
  const [view, setView] = useState<'levels' | 'lessons'>('levels');
  const [all, setAll] = useState(false);
  const [busy, setBusy] = useState('');

  const load = useCallback(async () => {
    try {
      const [l, s] = await Promise.all([rpc<Levels>('brain', 'agent_levels'), rpc<Lessons>('planning', 'lesson_records_list')]);
      setLevels(l); setLessons(s);
    } catch { setHidden(true); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const shown = useMemo(() => (levels?.agents || []).filter((a) => all || a.evidence.decisions > 0 || a.history.length > 0 || a.pending), [levels, all]);
  const pending = useMemo(() => (levels?.agents || []).filter((a) => a.pending), [levels]);

  if (hidden || !levels || !lessons) return null;

  const act = async (key: string, fn: () => Promise<unknown>, done: string) => {
    setBusy(key);
    try { await fn(); toast.success(done); await load(); } catch (e: any) { toast.error(e?.message || 'Could not save'); } finally { setBusy(''); }
  };
  const decide = (a: LevelAgent, approve: boolean) => {
    const note = approve ? null : window.prompt('Why is this declined?');
    if (!approve && note === null) return;
    act(a.agent, () => rpc('brain', 'decide_agent_level', { p_request: a.pending!.id, p_approve: approve, p_note: note }), approve ? `${a.name} is now ${a.pending!.to_name}` : 'Request declined');
  };
  const rollback = (a: LevelAgent) => {
    if (!window.confirm(`Roll ${a.name} back to ${NAMES[a.history[0].previous_level - 1]}?`)) return;
    act(a.agent, () => rpc('brain', 'rollback_agent_level', { p_agent: a.agent, p_note: null }), 'Level rolled back');
  };
  const lower = (a: LevelAgent, level: number) => {
    const note = window.prompt(`Why lower ${a.name} to ${NAMES[level - 1]}?`);
    if (!note) return;
    act(a.agent, () => rpc('brain', 'set_agent_level', { p_agent: a.agent, p_level: level, p_note: note }), 'Level lowered');
  };
  const review = (r: LessonRecord, action: 'approve' | 'activate' | 'retire') => {
    const note = action === 'retire' ? window.prompt('Why is this lesson retired?') : null;
    if (action === 'retire' && !note) return;
    act(r.id, () => rpc('planning', 'review_lesson', { p_record: r.id, p_action: action, p_note: note }),
      action === 'approve' ? 'Lesson approved' : action === 'activate' ? 'Lesson is active' : 'Lesson retired');
  };

  return (
    <Card title="Learning" aside={
      <span className="row-actions" role="group" aria-label="View">
        <button type="button" className={`small ${view === 'levels' ? 'primary' : 'ghost'}`} aria-pressed={view === 'levels'} onClick={() => setView('levels')}>
          Levels{pending.length ? ` (${pending.length} waiting)` : ''}
        </button>
        <button type="button" className={`small ${view === 'lessons' ? 'primary' : 'ghost'}`} aria-pressed={view === 'lessons'} onClick={() => setView('lessons')}>
          Lessons ({lessons.records.filter((r) => r.status !== 'retired').length})
        </button>
      </span>
    }>
      {view === 'levels' ? (
        <>
          <p className="muted small">
            A level is counted from each agent&apos;s own record here over the last 90 days: how many proposals a person decided, how many
            were approved as they were, edited or turned down, measured outcomes and accepted tasks. Fewer than 10 decisions stays Beginner.
            A level only makes an agent eligible for more autonomy; what it may do is still set in each agent&apos;s limits.
          </p>
          <label className="small"><input type="checkbox" checked={all} onChange={(e) => setAll(e.target.checked)} /> Show agents with no decisions yet</label>
          {shown.length === 0 && <p className="muted">No agent has a decided proposal in the last 90 days yet.</p>}
          <div className="stack">
            {shown.map((a) => (
              <div key={a.agent} className="card" style={{ padding: 12 }}>
                <div className="row-actions" style={{ alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
                  <strong>{a.name}</strong>
                  <span className="badge">Granted: {a.granted_name}</span>
                  <span className="muted small">Record supports: {a.evidence.level_name}</span>
                  {a.above_evidence && <span className="badge">Above what the record now supports</span>}
                </div>
                <p className="small" style={{ margin: '6px 0' }}>{a.evidence.why}</p>
                {a.evidence.next_needs.length > 0 && (
                  <p className="muted small" style={{ margin: 0 }}>Next level needs: {a.evidence.next_needs.join('; ')}</p>
                )}
                <div className="row-actions" style={{ gap: 8, marginTop: 8, flexWrap: 'wrap' }}>
                  {a.pending && (
                    <>
                      <span className="small">Request: {NAMES[a.pending.from_level - 1]} → {a.pending.to_name}</span>
                      {levels.can_decide && (
                        <>
                          <button type="button" className="small primary" disabled={busy === a.agent} onClick={() => decide(a, true)}>Approve</button>
                          <button type="button" className="small ghost" disabled={busy === a.agent} onClick={() => decide(a, false)}>Decline</button>
                        </>
                      )}
                    </>
                  )}
                  {!a.pending && a.eligible && (
                    <button type="button" className="small" disabled={busy === a.agent}
                      onClick={() => act(a.agent, () => rpc('brain', 'request_agent_level', { p_agent: a.agent, p_note: null }), 'Request sent to owners and admins')}>
                      Ask for {a.evidence.level_name}
                    </button>
                  )}
                  {levels.can_decide && a.history.length > 0 && (
                    <button type="button" className="small ghost" disabled={busy === a.agent} onClick={() => rollback(a)}>Roll back</button>
                  )}
                  {levels.can_decide && a.granted_level > 1 && (
                    <select aria-label={`Lower ${a.name}`} value="" disabled={busy === a.agent} onChange={(e) => e.target.value && lower(a, Number(e.target.value))}>
                      <option value="">Lower to…</option>
                      {NAMES.slice(0, a.granted_level - 1).map((n, i) => <option key={n} value={i + 1}>{n}</option>)}
                    </select>
                  )}
                </div>
                {a.history.length > 0 && (
                  <details style={{ marginTop: 6 }}>
                    <summary className="small">Level history ({a.history.length})</summary>
                    <ul className="small">
                      {a.history.map((h) => (
                        <li key={h.id}>{day(h.at)}: {KIND[h.kind]} {NAMES[h.previous_level - 1]} → {h.level_name}{h.by ? ` by ${h.by}` : ''}{h.note ? ` (${h.note})` : ''}</li>
                      ))}
                    </ul>
                  </details>
                )}
              </div>
            ))}
          </div>
        </>
      ) : (
        <>
          <p className="muted small">
            Lessons come only from this company&apos;s own decisions and measured outcomes, and point at the proposals or outcomes they came from.
            Confidence follows the sample: under 5 low, 5 to 19 medium, 20 or more high. A lesson is used only after a person approves it and makes it active.
          </p>
          {lessons.records.length === 0 && <p className="muted">No reviewed lessons yet.</p>}
          <div className="stack">
            {lessons.records.map((r) => (
              <div key={r.id} className="card" style={{ padding: 12, opacity: r.status === 'retired' ? 0.6 : 1 }}>
                <div className="row-actions" style={{ alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
                  <strong>{levels.agents.find((a) => a.agent === r.agent)?.name || r.agent}</strong>
                  <span className="badge">{r.status}</span>
                  <span className="muted small">{SOURCE[r.source]} · {r.sample} {r.sample === 1 ? 'item' : 'items'} · {r.confidence} confidence · version {r.version}</span>
                </div>
                <p className="small" style={{ margin: '6px 0' }}>{r.statement}</p>
                {lessons.can_decide && r.status !== 'retired' && (
                  <div className="row-actions" style={{ gap: 8 }}>
                    {r.status === 'proposed' && <button type="button" className="small primary" disabled={busy === r.id} onClick={() => review(r, 'approve')}>Approve</button>}
                    {r.status === 'approved' && <button type="button" className="small primary" disabled={busy === r.id} onClick={() => review(r, 'activate')}>Make active</button>}
                    <button type="button" className="small ghost" disabled={busy === r.id} onClick={() => review(r, 'retire')}>Retire</button>
                  </div>
                )}
                {r.history && r.history.length > 0 && (
                  <details style={{ marginTop: 6 }}>
                    <summary className="small">History ({r.history.length})</summary>
                    <ul className="small">
                      {r.history.map((h, i) => <li key={i}>{day(h.at)}: v{h.version} {h.action}{h.by ? ` by ${h.by}` : ''}{h.note ? ` (${h.note})` : ''}</li>)}
                    </ul>
                  </details>
                )}
              </div>
            ))}
          </div>
        </>
      )}
    </Card>
  );
}
