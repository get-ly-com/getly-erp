// Action levels and activity alerts (migration 1651). Owners and admins see, for the high-impact actions,
// who can read / prepare / execute / approve (from the Access Brain rules), the problems that follow from it,
// and rule-based alerts from the company's own logs with the evidence rows. Nothing here changes access.
// Hides itself if the functions are not there yet or fail.
import { useCallback, useEffect, useMemo, useState } from 'react';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { toast } from '@/components/Toast';
import a from '@/styles/access.module.css';

type Level = { user_id: string; email: string | null; base_role: string; action: string; label: string;
  read: boolean; prepare: boolean; execute: boolean | null; approve: boolean; highest: string };
type Issue = { user_id?: string; email?: string | null; label?: string; detail: string; risk: string; at?: string };
type Levels = { checked_at: string; actions: { key: string; label: string }[]; levels: Level[];
  violations: { prepare_and_approve: Issue[]; no_two_step: Issue[]; self_approved: Issue[] } };
type Alert = { rule: string; title: string; risk: 'high' | 'medium' | 'low'; email: string | null; at: string; detail: string;
  fingerprint: string; status: 'open' | 'reviewed'; review_note: string | null; evidence: Record<string, unknown>[] | null };
type Alerts = { checked_at: string; days: number; open: number; alerts: Alert[];
  not_enough_history: { rule: string; email?: string | null; detail: string }[]; rules: { rule: string; risk: string; text: string }[] };

const SEV: Record<string, string> = { high: a.high, medium: a.medium, low: a.low };
const LEVELS = ['read', 'prepare', 'execute', 'approve'] as const;

export default function AccessLevelsAlerts() {
  const [lv, setLv] = useState<Levels | null>(null);
  const [al, setAl] = useState<Alerts | null>(null);
  const [hidden, setHidden] = useState(false);
  const [showReviewed, setShowReviewed] = useState(false);
  const [open, setOpen] = useState<string | null>(null);

  const loadAlerts = useCallback(() => rpc<Alerts>('public', 'access_alerts', { p_days: 30, p_pay_days: 7 }).then(setAl), []);

  useEffect(() => {
    Promise.all([rpc<Levels>('public', 'access_levels').then(setLv), loadAlerts()]).catch(() => setHidden(true));
  }, [loadAlerts]);

  const people = useMemo(() => {
    const m = new Map<string, { email: string; role: string; rows: Record<string, Level> }>();
    (lv?.levels || []).forEach((l) => {
      const p = m.get(l.user_id) || { email: l.email || l.user_id, role: l.base_role, rows: {} };
      p.rows[l.action] = l;
      m.set(l.user_id, p);
    });
    return Array.from(m.values());
  }, [lv]);

  const review = async (x: Alert, status: 'open' | 'reviewed') => {
    try {
      await rpc('public', 'access_alert_review', { p_fingerprint: x.fingerprint, p_status: status, p_note: null });
      await loadAlerts();
    } catch (err: any) {
      toast.error(err.message);
    }
  };

  if (hidden || !lv || !al || !Array.isArray(lv.levels) || !Array.isArray(al.alerts)) return null;
  const v = lv.violations;
  const issues: Issue[] = [...v.prepare_and_approve, ...v.no_two_step,
    ...v.self_approved.map((s) => ({ ...s, detail: `${s.label || 'Item'}: ${s.detail}` }))];
  const shown = al.alerts.filter((x) => showReviewed || x.status === 'open');

  return (
    <>
      <div className="card">
        <div className={a.section}>
          <h2>Who can read, prepare, execute and approve</h2>
          <p className="muted">
            High-impact actions only, worked out from the Access Brain rules as of {formatDate(lv.checked_at)}. R = read, P = prepare,
            E = execute (a dash means that action has no separate execute permission), A = approve. Nothing here changes access.
          </p>
          <div style={{ overflowX: 'auto' }}>
            <table className="table">
              <thead>
                <tr><th>Person</th>{lv.actions.map((x) => <th key={x.key}>{x.label}</th>)}</tr>
              </thead>
              <tbody>
                {people.map((p) => (
                  <tr key={p.email}>
                    <td>{p.email}<div className="muted">{p.role}</div></td>
                    {lv.actions.map((x) => {
                      const r = p.rows[x.key];
                      return (
                        <td key={x.key} style={{ whiteSpace: 'nowrap', fontFamily: 'monospace' }}>
                          {r ? LEVELS.map((k) => (r[k] === null ? '-' : r[k] ? k[0].toUpperCase() : '·')).join(' ') : ''}
                        </td>
                      );
                    })}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <h3 style={{ marginTop: 16 }}>Problems ({issues.length})</h3>
          {issues.length === 0 ? <p className="muted">No one can prepare and approve the same action alone, every owner and admin has two-step sign-in, and no self-approvals are recorded.</p> : (
            <div className={a.findings}>
              {issues.map((x, i) => (
                <div key={i} className={a.finding}>
                  <span className={`${a.sev} ${SEV[x.risk] || ''}`}>{x.risk}</span>
                  <strong>{x.email || 'Someone'}</strong>
                  <p>{x.detail}{x.at ? ` (${formatDate(x.at)})` : ''}.</p>
                </div>
              ))}
            </div>
          )}
        </div>
      </div>

      <div className="card">
        <div className={a.section}>
          <h2>Activity alerts</h2>
          <p className="muted">
            {al.open} open from the last {al.days} days. Fixed rules on your own export, sign-in, access, bank-detail and payment
            records; each person is compared only with their own history. No scores.
          </p>
          <label className="muted" style={{ display: 'block', marginBottom: 8 }}>
            <input type="checkbox" checked={showReviewed} onChange={(e) => setShowReviewed(e.target.checked)} /> Show reviewed
          </label>
          {shown.length === 0 ? <p className="muted">Nothing to review.</p> : (
            <div className={a.findings}>
              {shown.map((x) => (
                <div key={x.fingerprint} className={a.finding}>
                  <span className={`${a.sev} ${SEV[x.risk] || ''}`}>{x.risk}</span>
                  <strong>{x.title}</strong>
                  <p>
                    {x.email ? `${x.email}: ` : ''}{x.detail}.{' '}
                    <button type="button" className="link" onClick={() => setOpen(open === x.fingerprint ? null : x.fingerprint)}>
                      {open === x.fingerprint ? 'Hide evidence' : 'Evidence'}
                    </button>{' '}
                    {x.status === 'open'
                      ? <button type="button" className="link" onClick={() => review(x, 'reviewed')}>Mark reviewed</button>
                      : <button type="button" className="link" onClick={() => review(x, 'open')}>Reopen</button>}
                  </p>
                  {open === x.fingerprint && (
                    <pre style={{ whiteSpace: 'pre-wrap', fontSize: 12 }}>{JSON.stringify(x.evidence, null, 2)}</pre>
                  )}
                </div>
              ))}
            </div>
          )}
          {al.not_enough_history.length > 0 && (
            <p className="muted" style={{ marginTop: 12 }}>
              Not enough history yet: {al.not_enough_history.map((n) => `${n.email ? n.email + ' - ' : ''}${n.detail.replace(/^Not enough history: /, '')}`).join('; ')}.
            </p>
          )}
          <details style={{ marginTop: 12 }}>
            <summary className="muted">Rules</summary>
            <ul>{al.rules.map((r) => <li key={r.rule}><strong>{r.risk}</strong>: {r.text}</li>)}</ul>
          </details>
        </div>
      </div>
    </>
  );
}
