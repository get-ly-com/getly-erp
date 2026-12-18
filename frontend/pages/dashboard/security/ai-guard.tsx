import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import SecurityNav from '@/components/SecurityNav';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { PageHead } from '@/components/AccountingKit';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// AI guard (migration 8610): what the guard blocked or flagged on AI calls, every action an AI agent took,
// and the company's switches. Owners and admins only (the database refuses everyone else).
export default function AiGuard() {
  return <AppShell><AiGuardApp /></AppShell>;
}

type Settings = { enabled: boolean; block_injection: boolean; mask_pii: boolean; log_agent_actions: boolean; updated_at: string | null };
type Reason = { rule: string; label: string; severity: 'flag' | 'block'; sample: string };
type GuardEvent = { id: number; feature: string; verdict: 'flag' | 'block'; reasons: Reason[]; masked: number; by: string | null; at: string };
type Action = {
  id: number; source: 'agent_task' | 'ai_staff' | 'app'; agent: string; action: string; inputs: string; result: string;
  blocked: boolean; flagged: boolean; reason: string | null; by: string | null; at: string;
};
type Overview = {
  settings: Settings;
  counts: { blocked_30d: number; flagged_30d: number; masked_30d: number; actions_30d: number; actions_flagged_30d: number };
  events: GuardEvent[];
  actions: Action[];
};

const SWITCHES: { key: keyof Omit<Settings, 'updated_at'>; label: string; line: string }[] = [
  { key: 'enabled', label: 'AI guard', line: 'Check every request to the AI before it leaves ErpJoy.' },
  { key: 'block_injection', label: 'Stop unsafe requests', line: 'When text tries to take over the AI (for example “ignore previous instructions”), stop the request. Off: let it through and only flag it here.' },
  { key: 'mask_pii', label: 'Hide personal data from the AI', line: 'Replace emails, phone numbers, card numbers, IBANs and ID numbers with placeholders before the AI sees them. The answer gets the real values back.' },
  { key: 'log_agent_actions', label: 'Keep a log of AI agent actions', line: 'Record every job an AI agent is given or finishes, and every AI staff run.' }
];
const SOURCE: Record<Action['source'], string> = { agent_task: 'Agent job', ai_staff: 'AI staff', app: 'App' };
const actionLabel = (a: string) => a.replace(/^task_/, 'Job ').replace(/_/g, ' ').replace(/^\w/, (c) => c.toUpperCase());

function AiGuardApp() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [onlyIssues, setOnlyIssues] = useState(false);
  const { busy, run } = useSubmit();

  const load = useCallback(() => {
    setError('');
    return rpc<Overview>('public', 'ai_guard_overview', { p_limit: 200, p_only_issues: onlyIssues })
      .then(setData).catch((e) => setError(e.message || 'The AI guard did not load.'));
  }, [onlyIssues]);
  useEffect(() => { load(); }, [load]);

  const toggle = async (key: keyof Omit<Settings, 'updated_at'>) => {
    if (!data) return;
    const next = { ...data.settings, [key]: !data.settings[key] };
    if (data.settings[key] && key !== 'log_agent_actions') {
      const ok = await confirmDialog(`Turn off “${SWITCHES.find((s) => s.key === key)?.label}”?`, {
        detail: key === 'enabled' ? 'Requests go to the AI without any check or masking.' : key === 'mask_pii' ? 'The AI will see real personal data.' : 'Unsafe requests are only flagged, not stopped.',
        confirmLabel: 'Turn off'
      });
      if (!ok) return;
    }
    run(async () => {
      try {
        const saved = await rpc<Settings>('public', 'ai_guard_settings_save', {
          p_enabled: next.enabled, p_block_injection: next.block_injection, p_mask_pii: next.mask_pii, p_log_agent_actions: next.log_agent_actions
        });
        setData({ ...data, settings: saved });
        toast.success('AI guard setting saved');
      } catch (err: any) { toast.error('Could not save the setting', { detail: err.message }); }
    });
  };

  const head = (
    <>
      <PageHead title="AI guard" line="What the guard stopped or flagged before it reached the AI, and every action your AI agents took." />
      <SecurityNav />
    </>
  );

  if (error && !data) return <div className="stack">{head}<ErrorNotice title="The AI guard didn't load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack" role="status" aria-label="Loading AI guard">{head}<SkeletonStats count={4} /><Skeleton height={200} /></div>;

  const c = data.counts;
  return (
    <div className="stack">
      {head}
      <div className="stats">
        <div className="card"><div className="stat-label">Stopped, last 30 days</div><div className="stat-value">{c.blocked_30d}</div></div>
        <div className="card"><div className="stat-label">Flagged, last 30 days</div><div className="stat-value">{c.flagged_30d}</div></div>
        <div className="card"><div className="stat-label">Personal details hidden</div><div className="stat-value">{c.masked_30d}</div></div>
        <div className="card"><div className="stat-label">Agent actions, last 30 days</div><div className="stat-value">{c.actions_30d}</div></div>
      </div>

      <section className="card stack" aria-labelledby="guard-switches">
        <h2 id="guard-switches">Settings for your company</h2>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Setting</th><th>What it does</th><th>State</th></tr></thead>
            <tbody>
              {SWITCHES.map((s) => {
                const on = data.settings[s.key];
                const disabled = busy || (s.key !== 'enabled' && s.key !== 'log_agent_actions' && !data.settings.enabled);
                return (
                  <tr key={s.key}>
                    <td>{s.label}</td>
                    <td className="muted">{s.line}</td>
                    <td>
                      <button type="button" role="switch" aria-checked={on} aria-label={s.label} className={`btn small ${on ? 'primary' : 'ghost'}`} onClick={() => toggle(s.key)} disabled={disabled}>
                        {on ? 'On' : 'Off'}
                      </button>
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
        {data.settings.updated_at && <p className="muted">Last changed {formatDate(data.settings.updated_at)}.</p>}
      </section>

      <section className="card stack" aria-labelledby="guard-events">
        <h2 id="guard-events">Stopped and flagged requests</h2>
        <p className="muted">Only the reason and a short piece of the text are kept, with personal details already hidden.</p>
        {data.events.length === 0 ? (
          <EmptyState icon="shield" title="Nothing stopped or flagged" line="When the guard stops or flags a request to the AI, it shows up here." compact />
        ) : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>When</th><th>Feature</th><th>Result</th><th>Why</th><th>Personal details hidden</th><th>By</th></tr></thead>
              <tbody>
                {data.events.map((e) => (
                  <tr key={e.id}>
                    <td>{formatDate(e.at)}</td>
                    <td>{e.feature}</td>
                    <td><span className={`badge ${e.verdict === 'block' ? 'overdue' : 'due'}`}>{e.verdict === 'block' ? 'Stopped' : 'Flagged'}</span></td>
                    <td className="muted">
                      {e.reasons.map((r) => (
                        <div key={r.rule}>{r.label}{r.sample ? <> : <q>{r.sample}</q></> : null}</div>
                      ))}
                    </td>
                    <td>{e.masked}</td>
                    <td className="muted">{e.by || 'Scheduled work'}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>

      <section className="card stack" aria-labelledby="agent-actions">
        <h2 id="agent-actions">AI agent actions</h2>
        <label style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
          <input type="checkbox" checked={onlyIssues} onChange={(e) => setOnlyIssues(e.target.checked)} />
          Show only stopped or flagged actions{c.actions_flagged_30d ? ` (${c.actions_flagged_30d} in the last 30 days)` : ''}
        </label>
        {data.actions.length === 0 ? (
          <EmptyState icon="inbox" title={onlyIssues ? 'No stopped or flagged actions' : 'No agent actions yet'} line="Jobs given to AI agents and AI staff runs are recorded here." compact />
        ) : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>When</th><th>Type</th><th>Agent</th><th>Action</th><th>Asked</th><th>Result</th><th>Stopped</th><th>By</th></tr></thead>
              <tbody>
                {data.actions.map((a) => (
                  <tr key={a.id}>
                    <td>{formatDate(a.at)}</td>
                    <td>{SOURCE[a.source]}</td>
                    <td>{a.agent}</td>
                    <td>{actionLabel(a.action)}</td>
                    <td className="muted">{a.inputs || '-'}</td>
                    <td className="muted">{a.result || '-'}</td>
                    <td>
                      {a.blocked ? <span className="badge overdue">Yes</span> : a.flagged ? <span className="badge due">Flagged</span> : 'No'}
                      {a.reason && <div className="muted">{a.reason}</div>}
                    </td>
                    <td className="muted">{a.by || '-'}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>
    </div>
  );
}
