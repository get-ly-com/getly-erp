import Link from 'next/link';
import { useCallback, useEffect, useMemo, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import EmptyState from '@/components/EmptyState';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Autonomy levels enforced by the database (migration 3020): one level per action an agent can take.
// "Not set" means the agent works exactly as before. Promotions are suggested from the record and an
// owner accepts them; a turned-down proposal or a failed check lowers the level by one on its own.
// Hidden until the migration is applied (the overview call fails, so nothing renders).

type Rec = { clean: number; edited: number; rejected: number; pass: number; fail: number; pending: number };
type Kind = {
  agent: string; kind: string; label: string; risk_class: 'internal' | 'money' | 'outside_message' | 'delete';
  drafts_only: boolean; has_check: boolean; max_level: number; cap: number; owner_cap: number;
  level: number | null; owner_raised: boolean; updated_at: string | null; updated_by: string | null;
  auto_configured: boolean; record: Rec; next_needs: { clean: number; pass: number } | null;
};
type Suggestion = { id: string; agent: string; kind: string; label: string; from_level: number; to_level: number; evidence: Rec & { since: string }; created_at: string };
type History = { id: string; label: string; from_level: number | null; to_level: number | null; reason: string; note: string | null; at: string; by: string | null };
type Check = { id: string; label: string; title: string | null; status: 'pending' | 'pass' | 'fail' | 'nothing' | 'no_check'; note: string | null; created_at: string; checked_at: string | null; source: string };
type Rule = { id: string; label: string; rule: 'max_total' | 'max_items'; value: number | null; sample: number; status: 'active' | 'off'; evidence: { edited?: number; rejected?: number; reject_reasons?: Record<string, number> } };
type Waiting = { id: string; agent: string; title: string; items: number; total: number | null; currency: string; created_at: string; level: number; label: string };
type Overview = {
  role: string; can_manage: boolean; is_owner: boolean; kinds: Kind[]; suggestions: Suggestion[]; history: History[];
  verifications: Check[]; verification_counts: { pass: number; fail: number; pending: number; other: number }; rules: Rule[]; awaiting: Waiting[];
};

const LEVELS: { short: string; name: string; line: string }[] = [
  { short: 'L0', name: 'Observe', line: 'Runs and shows what it found. Nothing can be approved.' },
  { short: 'L1', name: 'Recommend', line: 'You can accept a proposal as advice. ErpJoy carries nothing out; you do the work.' },
  { short: 'L2', name: 'Prepare', line: 'Like L1, but actions that only make drafts (draft orders, draft bills) can run.' },
  { short: 'L3', name: 'Execute after approval', line: 'A person approves each proposal, then ErpJoy carries it out.' },
  { short: 'L4', name: 'Execute within limits, then notify', line: 'May approve on its own inside the limits on the Agents page. Owners and admins get a notice each time.' },
  { short: 'L5', name: 'Execute fully within policy', line: 'Same limits, no notice each time. Every run still shows in the history and gets checked.' }
];
const levelName = (l: number | null) => (l === null ? 'Not set' : `${LEVELS[l].short} ${LEVELS[l].name}`);
const CLASS: Record<Kind['risk_class'], { text: string; badge: string }> = {
  internal: { text: 'Inside ErpJoy', badge: 'inactive' },
  money: { text: 'Money', badge: 'rejected' },
  outside_message: { text: 'Outside message', badge: 'pending' },
  delete: { text: 'Deletes', badge: 'rejected' }
};
const CHECK: Record<Check['status'], { text: string; badge: string }> = {
  pass: { text: 'Confirmed', badge: 'active' },
  fail: { text: 'Not confirmed', badge: 'rejected' },
  pending: { text: 'Waiting', badge: 'pending' },
  nothing: { text: 'Nothing to check', badge: 'inactive' },
  no_check: { text: 'No automatic check yet', badge: 'inactive' }
};
const REASON: Record<string, string> = {
  set: 'Set by a person', cleared: 'Cleared (works as before)', promotion_accepted: 'Promotion accepted',
  demoted_rejected: 'Lowered: proposal turned down', demoted_failed_check: 'Lowered: check failed'
};
const when = (iso: string | null) => (iso ? new Date(iso).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' }) : '');

export default function AutonomyLevels() {
  const [d, setD] = useState<Overview | null>(null);
  const [filter, setFilter] = useState<'agents' | 'set' | 'brain' | 'all'>('agents');
  const busy = useSubmit();

  const load = useCallback(() => {
    rpc<Overview>('brain', 'autonomy_overview').then(setD).catch(() => setD(null));
  }, []);
  useEffect(() => { load(); }, [load]);

  const kinds = useMemo(() => (d?.kinds || []).filter((k) =>
    filter === 'all' ? true : filter === 'set' ? k.level !== null : filter === 'brain' ? k.agent === 'brain' : k.agent !== 'brain'), [d, filter]);

  if (!d) return null;
  const manage = d.can_manage;

  const act = (task: () => Promise<unknown>, ok: string, detail?: string) => busy.run(async () => {
    try { await task(); toast.success(ok, detail ? { detail } : undefined); load(); }
    catch (err: any) { toast.error('Not changed', { detail: err.message }); }
  });

  const setLevel = (k: Kind, value: string) => {
    const level = value === '' ? null : Number(value);
    let note: string | null = null;
    let sensitive = false;
    if (level !== null && level > 3) {
      note = window.prompt(`Why may “${k.label}” run on its own? This is saved in the history.`) || '';
      if (note.trim().length < 3) return;
      if (k.risk_class !== 'internal') {
        sensitive = window.confirm(`“${k.label}” is ${CLASS[k.risk_class].text.toLowerCase()}. As the owner, do you allow it above L3? It can never go above L4.`);
        if (!sensitive) return;
      }
    }
    act(() => rpc('brain', 'autonomy_set_level', { p_agent: k.agent, p_kind: k.kind, p_level: level, p_note: note, p_allow_sensitive: sensitive }),
      level === null ? `${k.label}: works as before` : `${k.label}: ${levelName(level)}`,
      level !== null && level >= 4 ? 'It also needs auto mode and a limit on the Agents page; without them every run still waits for you.' : undefined);
  };

  return (
    <>
      <Card title="Autonomy levels" aside={`${d.kinds.filter((k) => k.level !== null).length} of ${d.kinds.length} actions set · not set means it works as today`}>
        <details style={{ marginBottom: 10 }}>
          <summary className="small">What each level allows</summary>
          <ul className="small" style={{ margin: '6px 0 0', paddingLeft: 18 }}>
            {LEVELS.map((l) => <li key={l.short}><strong>{l.short} {l.name}:</strong> {l.line}</li>)}
            <li>Money, messages to people outside the company and deletes stay at L3 or below unless an owner raises them, and never go above L4.</li>
            <li>A proposal turned down, or a check that finds the work wasn’t done, lowers the level by one at once (never below L1).</li>
            <li>A promotion is suggested after approvals without changes and passed checks since the last change. Only an owner accepts it.</li>
          </ul>
        </details>

        {d.suggestions.length > 0 && (
          <div className="stack" style={{ marginBottom: 12 }}>
            {d.suggestions.map((s) => (
              <div key={s.id} className="notice" style={{ margin: 0, display: 'flex', gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
                <span style={{ flex: 1, minWidth: 220 }}>
                  <strong>{s.label}</strong> is ready for <strong>{levelName(s.to_level)}</strong>: {s.evidence.clean} approvals without changes and {s.evidence.pass} passed checks since {when(s.evidence.since)}, none turned down or failed.
                </span>
                {d.is_owner ? (
                  <span className="row-actions">
                    <button className="small" disabled={busy.busy} onClick={() => act(() => rpc('brain', 'autonomy_decide_suggestion', { p_suggestion: s.id, p_accept: true, p_note: null }), `${s.label}: ${levelName(s.to_level)}`)}>Accept</button>
                    <button className="small ghost" disabled={busy.busy} onClick={() => act(() => rpc('brain', 'autonomy_decide_suggestion', { p_suggestion: s.id, p_accept: false, p_note: null }), 'Promotion declined')}>Decline</button>
                  </span>
                ) : <span className="muted small">An owner decides</span>}
              </div>
            ))}
          </div>
        )}

        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', marginBottom: 10 }}>
          <select value={filter} onChange={(e) => setFilter(e.target.value as typeof filter)} aria-label="Which actions">
            <option value="agents">Agents</option>
            <option value="brain">Business Brain ideas</option>
            <option value="set">Only actions with a level</option>
            <option value="all">Everything</option>
          </select>
        </div>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Action</th><th>Kind</th><th>Level</th><th className="num">Since last change</th><th>Next step needs</th></tr></thead>
            <tbody>
              {kinds.length === 0 && <tr><td colSpan={5}><EmptyState compact icon="brain" title="Nothing here yet" line="Pick another view, or set a level for an action." /></td></tr>}
              {kinds.map((k) => {
                const top = d.is_owner ? k.owner_cap : Math.min(3, k.cap);
                const r = k.record;
                return (
                  <tr key={`${k.agent}:${k.kind}`}>
                    <td>
                      <strong className="small">{k.label}</strong>
                      {k.auto_configured && <span className="muted small"> · auto mode on in limits</span>}
                    </td>
                    <td className="small">
                      <span className={`badge ${CLASS[k.risk_class].badge}`}>{CLASS[k.risk_class].text}</span>
                      {k.drafts_only && <span className="muted"> · drafts only</span>}
                    </td>
                    <td>
                      {manage ? (
                        <select value={k.level === null ? '' : String(k.level)} disabled={busy.busy} aria-label={`Level for ${k.label}`} onChange={(e) => setLevel(k, e.target.value)}>
                          <option value="">Not set (as today)</option>
                          {LEVELS.slice(0, top + 1).map((l, i) => <option key={l.short} value={i}>{l.short} {l.name}</option>)}
                        </select>
                      ) : <span className="small">{levelName(k.level)}</span>}
                      {k.level !== null && k.updated_at && <div className="muted small">{k.updated_by ? `by ${k.updated_by}` : 'automatic'}, {when(k.updated_at)}</div>}
                    </td>
                    <td className="num small" title="Approved without changes / with items taken out / turned down · checks confirmed / not confirmed">
                      {r.clean} / {r.edited} / {r.rejected}{(r.pass || r.fail) ? ` · ${r.pass}✓ ${r.fail}✗` : ''}
                    </td>
                    <td className="muted small">
                      {k.level === null ? 'Set a level to start the record'
                        : k.level === 0 ? 'Raised by a person only'
                        : !k.next_needs ? (k.level >= k.owner_cap ? 'Highest level for this action' : 'An owner must raise it above L3')
                        : `${Math.max(0, k.next_needs.clean - r.clean)} more approvals without changes${k.next_needs.pass ? `, ${Math.max(0, k.next_needs.pass - r.pass)} more passed checks${k.has_check ? '' : ' (no automatic check yet)'}` : ''}`}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      </Card>

      {d.awaiting.length > 0 && (
        <Card title="Waiting at L0 to L2" aside="ErpJoy won’t carry these out at their level">
          <div className="table-wrap">
            <table>
              <thead><tr><th>Proposal</th><th>Level</th><th className="num">Items</th><th /></tr></thead>
              <tbody>
                {d.awaiting.map((w) => (
                  <tr key={w.id}>
                    <td className="small"><strong>{w.title}</strong><div className="muted">{w.label}</div></td>
                    <td className="small">{levelName(w.level)}</td>
                    <td className="num">{w.items}</td>
                    <td>
                      <div className="row-actions">
                        {manage && w.level > 0 && <button className="small" disabled={busy.busy} onClick={() => act(() => rpc('brain', 'autonomy_accept', { p_proposal: w.id, p_note: null }), 'Accepted as advice', 'Nothing was carried out. Do the work from the proposal’s links.')}>Accept as advice</button>}
                        <Link className="small" href="/dashboard/brain/agents">Open in Agents</Link>
                      </div>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </Card>
      )}

      <Card title="Did it really happen?" aside={`Last 30 days: ${d.verification_counts.pass} confirmed · ${d.verification_counts.fail} not confirmed · ${d.verification_counts.pending} waiting`}>
        <p className="muted small" style={{ marginTop: 0 }}>
          After an agent acts, a separate check reads your records (the reminder in the send log, the purchase order and its lines, the bank line matched, the task in CRM) and confirms it. Checks run every 15 minutes.
        </p>
        {manage && <button className="small ghost" disabled={busy.busy} onClick={() => act(() => rpc('brain', 'autonomy_refresh'), 'Checked', 'Waiting checks ran and promotions were looked for.')}>Check now</button>}
        {d.verifications.length === 0 ? (
          <EmptyState compact icon="brain" title="No checks yet" line="When an approved proposal is carried out, its check shows here." />
        ) : (
          <div className="table-wrap" style={{ marginTop: 8 }}>
            <table>
              <thead><tr><th>When</th><th>Action</th><th>Result</th><th>What was found</th></tr></thead>
              <tbody>
                {d.verifications.slice(0, 20).map((v) => (
                  <tr key={v.id}>
                    <td className="small">{when(v.checked_at || v.created_at)}</td>
                    <td className="small"><strong>{v.title || v.label}</strong><div className="muted">{v.label}</div></td>
                    <td><span className={`badge ${CHECK[v.status].badge}`}>{CHECK[v.status].text}</span></td>
                    <td className="muted small">{v.note || (v.status === 'pending' ? 'Not checked yet' : '')}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Card>

      {d.rules.length > 0 && (
        <Card title="Rules learned from your decisions" aside="They only ever hold more for you, never allow more">
          <div className="table-wrap">
            <table>
              <thead><tr><th>Action</th><th>Rule</th><th>Status</th><th /></tr></thead>
              <tbody>
                {d.rules.map((r) => (
                  <tr key={r.id}>
                    <td className="small">{r.label}</td>
                    <td className="small">
                      {r.rule === 'max_total'
                        ? `Don’t approve on its own above ${r.value === null ? 'the largest total you approved' : r.value.toLocaleString()}`
                        : `Don’t approve on its own with more than ${r.value} items`}
                      <span className="muted"> · from {r.sample} approvals without changes{r.evidence.edited ? `, ${r.evidence.edited} edited` : ''}{r.evidence.rejected ? `, ${r.evidence.rejected} turned down` : ''}</span>
                    </td>
                    <td><span className={`badge ${r.status === 'active' ? 'active' : 'inactive'}`}>{r.status === 'active' ? 'In use' : 'Off'}</span></td>
                    <td>{manage && <button className="small ghost" disabled={busy.busy} onClick={() => act(() => rpc('brain', 'autonomy_set_rule', { p_rule: r.id, p_on: r.status !== 'active' }), r.status === 'active' ? 'Rule switched off' : 'Rule back in use')}>{r.status === 'active' ? 'Switch off' : 'Use again'}</button>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </Card>
      )}

      <Card title="Level history" aside="Every change, who made it and why">
        {d.history.length === 0 ? (
          <EmptyState compact icon="brain" title="No changes yet" line="Each level change shows here." />
        ) : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>When</th><th>Action</th><th>Change</th><th>Why</th><th>Who</th></tr></thead>
              <tbody>
                {d.history.slice(0, 20).map((h) => (
                  <tr key={h.id}>
                    <td className="small">{when(h.at)}</td>
                    <td className="small">{h.label}</td>
                    <td className="small">{levelName(h.from_level)} → {levelName(h.to_level)}</td>
                    <td className="muted small">{REASON[h.reason] || h.reason}{h.note ? `: ${h.note}` : ''}</td>
                    <td className="small">{h.by || 'Automatic'}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Card>
    </>
  );
}
