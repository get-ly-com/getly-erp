import { useCallback, useEffect, useState } from 'react';
import Drawer from '@/components/Drawer';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Who answers for each AI agent, and how its work has actually gone. The owner is a named person
// in the company; an agent can't run on auto without one. The track record is counted from the
// agent's own proposals, decisions and measured outcomes. Hidden when brain.agent_profiles isn't there.

export type Track = {
  made: number; pending: number; replaced: number; approved_as_is: number; approved_edited: number | null;
  rejected: number; auto_done: number; failed: number; outcomes: Record<string, number>; measured: number;
  approval_rate: number | null; edit_rate: number | null;
};
export type AgentProfile = {
  agent: string; family: 'brain' | 'workforce'; name: string;
  department_id: string | null; department: string | null;
  owner_user: string | null; owner_email: string | null; owner_name: string | null; owner_employee_id: string | null; owner_left: boolean;
  job: string | null; updated_at: string | null;
  policy: {
    mode: 'off' | 'suggest' | 'auto'; paused: boolean; enabled: boolean; has_limits?: boolean;
    auto_approve_below?: number | null; daily_action_cap?: number | null; daily_spend_cap?: number | null;
    tools?: string[]; approval_rule?: string;
  };
  d30: Track; d90: Track;
};
export type AgentProfilesData = {
  role: string; can_edit: boolean;
  departments: { id: string; name: string }[];
  members: { user_id: string; email: string; name: string | null; role: string }[];
  agents: AgentProfile[];
};

export const loadAgentProfiles = () => rpc<AgentProfilesData>('brain', 'agent_profiles').catch(() => null);

const OUTCOME: Record<string, string> = { worked: 'worked', no_result: 'no result', partly: 'partly worked', didnt: 'didn’t work' };
const pct = (n: number | null) => (n === null ? '–' : `${n}%`);
export const ownerLabel = (a: AgentProfile) => a.owner_name || a.owner_email || '';

// What the agent may prepare, read from its existing policy (nothing is stored twice).
export function preparesLine(a: AgentProfile) {
  const p = a.policy;
  if (p.paused) return 'Paused: prepares nothing and carries out nothing until resumed.';
  if (p.mode === 'off' || !p.enabled) return 'Off: prepares nothing.';
  if (a.family === 'workforce') return p.approval_rule || 'Prepares suggestions only. A person decides each one.';
  if (p.mode === 'auto') {
    const caps = [p.daily_action_cap != null ? `at most ${p.daily_action_cap} items a day` : '', p.daily_spend_cap != null ? `at most ${p.daily_spend_cap} a day` : ''].filter(Boolean).join(', ');
    return `Prepares proposals and may carry out ones below ${p.auto_approve_below ?? 'its limit'} on its own${caps ? ` (${caps})` : ''}, only when the person who set auto runs it. Everything else waits for an owner or admin.`;
  }
  return 'Prepares proposals only. An owner or admin approves each one before anything happens.';
}

function outcomesLine(t: Track) {
  if (!t.measured) return 'None measured';
  return Object.entries(t.outcomes).map(([k, n]) => `${n} ${OUTCOME[k] || k.replace(/_/g, ' ')}`).join(', ');
}

export default function AgentProfiles({ family, title = 'Owners and track record' }: { family: 'brain' | 'workforce'; title?: string }) {
  const [data, setData] = useState<AgentProfilesData | null>(null);
  const [hidden, setHidden] = useState(false);
  const [days, setDays] = useState<30 | 90>(30);
  const [open, setOpen] = useState<AgentProfile | null>(null);

  const load = useCallback(async () => {
    const d = await loadAgentProfiles();
    if (!d) { setHidden(true); return; }
    setData(d);
    setOpen((cur) => (cur ? d.agents.find((x) => x.agent === cur.agent) || null : null));
  }, []);
  useEffect(() => { load(); }, [load]);

  if (hidden || !data) return null;
  const rows = data.agents.filter((a) => a.family === family);
  if (!rows.length) return null;
  const noOwner = rows.filter((a) => !a.owner_user).length;

  return (
    <Card title={title} aside={
      <span className="row-actions" role="group" aria-label="Period">
        <button type="button" className={`small ${days === 30 ? 'primary' : 'ghost'}`} aria-pressed={days === 30} onClick={() => setDays(30)}>30 days</button>
        <button type="button" className={`small ${days === 90 ? 'primary' : 'ghost'}`} aria-pressed={days === 90} onClick={() => setDays(90)}>90 days</button>
      </span>
    }>
      <p className="muted small" style={{ marginTop: 0 }}>
        Each AI agent has a named person who answers for it. Numbers are counted from the agent&apos;s own proposals and decisions in the last {days} days.
        {noOwner > 0 && ` ${noOwner} ${noOwner === 1 ? 'agent has' : 'agents have'} no owner yet${family === 'brain' ? ' and can’t be set to auto' : ''}.`}
      </p>
      <div className="table-wrap">
        <table>
          <thead>
            <tr>
              <th>Agent</th><th>Owner</th><th>Department</th>
              <th className="num">Prepared</th><th className="num">Approved</th>
              {family === 'brain' && <th className="num">After edit</th>}
              <th className="num">Turned down</th>
              {family === 'brain' && <th className="num">Auto</th>}
              <th className="num">Approval rate</th>
              {family === 'brain' && <th className="num">Edit rate</th>}
              <th>Outcomes</th>
            </tr>
          </thead>
          <tbody>
            {rows.map((a) => {
              const t = days === 30 ? a.d30 : a.d90;
              return (
                <tr key={a.agent}>
                  <td><button type="button" className="link" onClick={() => setOpen(a)}><strong>{a.name}</strong></button></td>
                  <td>{a.owner_user ? ownerLabel(a) : <span className={a.owner_left ? 'badge inactive' : 'muted small'}>{a.owner_left ? 'Owner left' : 'No owner'}</span>}</td>
                  <td className="muted small">{a.department || '–'}</td>
                  <td className="num">{t.made}</td>
                  <td className="num">{t.approved_as_is}</td>
                  {family === 'brain' && <td className="num">{t.approved_edited ?? '–'}</td>}
                  <td className="num">{t.rejected}</td>
                  {family === 'brain' && <td className="num">{t.auto_done}</td>}
                  <td className="num">{pct(t.approval_rate)}</td>
                  {family === 'brain' && <td className="num">{pct(t.edit_rate)}</td>}
                  <td className="muted small">{outcomesLine(t)}</td>
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>
      <p className="muted small" style={{ marginBottom: 0 }}>
        Approval rate is approved out of everything a person decided. {family === 'brain' ? 'After edit means it was approved with some items taken out; auto means it was carried out under the auto limit set by an owner or admin. ' : ''}
        Proposals replaced by a newer run or still waiting count as prepared but not decided. Agents never approve their own work.
      </p>
      <Drawer open={!!open} title={open?.name} subtitle={open ? (open.family === 'brain' ? 'Brain agent' : 'AI workforce agent') : ''} onClose={() => setOpen(null)}>
        {open && <ProfileView key={`${open.agent}-${open.updated_at || ''}`} agent={open} data={data} onSaved={load} />}
      </Drawer>
    </Card>
  );
}

function ProfileView({ agent: a, data, onSaved }: { agent: AgentProfile; data: AgentProfilesData; onSaved: () => void }) {
  const [department, setDepartment] = useState(a.department_id || '');
  const [owner, setOwner] = useState(a.owner_user || '');
  const [job, setJob] = useState(a.job || '');
  const saving = useSubmit();

  const save = () => saving.run(async () => {
    try {
      await rpc('brain', 'save_agent_profile', { p_agent: a.agent, p_department: department || null, p_owner: owner || null, p_job: job.trim() || null });
      toast.success('Profile saved');
      onSaved();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });

  return (
    <div className="stack">
      <dl className="stack" style={{ gap: 6, margin: 0 }}>
        <div><dt className="muted small">Owner (answers for this agent)</dt><dd style={{ margin: 0 }}>{a.owner_user ? `${ownerLabel(a)}${a.owner_name && a.owner_email ? ` (${a.owner_email})` : ''}` : a.owner_left ? 'The owner has left the company. Name a new one.' : 'No owner yet'}</dd></div>
        <div><dt className="muted small">Department</dt><dd style={{ margin: 0 }}>{a.department || 'Not set'}</dd></div>
        <div><dt className="muted small">Job</dt><dd style={{ margin: 0 }}>{a.job || 'Not written yet'}</dd></div>
        <div><dt className="muted small">What it may prepare (from its limits)</dt><dd style={{ margin: 0 }}>{preparesLine(a)}</dd></div>
        {a.family === 'workforce' && !!a.policy.tools?.length && <div><dt className="muted small">Tools it may call</dt><dd style={{ margin: 0 }}><code>{a.policy.tools.join(', ')}</code></dd></div>}
      </dl>

      <div className="table-wrap">
        <table>
          <thead><tr><th>Track record</th><th className="num">30 days</th><th className="num">90 days</th></tr></thead>
          <tbody>
            {([
              ['Prepared', (t: Track) => t.made],
              ['Approved as it was', (t: Track) => t.approved_as_is],
              ...(a.family === 'brain' ? [['Approved after edit', (t: Track) => t.approved_edited ?? '–'], ['Carried out on auto', (t: Track) => t.auto_done]] as const : []),
              ['Turned down', (t: Track) => t.rejected],
              ['Approved but couldn’t be carried out', (t: Track) => t.failed],
              ['Waiting', (t: Track) => t.pending],
              ['Replaced by a newer run', (t: Track) => t.replaced],
              ['Approval rate', (t: Track) => pct(t.approval_rate)],
              ...(a.family === 'brain' ? [['Edit rate', (t: Track) => pct(t.edit_rate)]] as const : []),
              ['Outcomes measured', (t: Track) => outcomesLine(t)]
            ] as [string, (t: Track) => string | number][]).map(([label, f]) => (
              <tr key={label}><td>{label}</td><td className="num">{f(a.d30)}</td><td className="num">{f(a.d90)}</td></tr>
            ))}
          </tbody>
        </table>
      </div>

      {data.can_edit ? (
        <div className="stack" style={{ gap: 8 }}>
          <h4 style={{ margin: 0 }}>Edit profile</h4>
          <label className="small">Owner
            <select value={owner} onChange={(e) => setOwner(e.target.value)}>
              <option value="">No owner</option>
              {data.members.map((m) => <option key={m.user_id} value={m.user_id}>{m.name ? `${m.name} (${m.email})` : m.email}</option>)}
            </select>
          </label>
          <label className="small">Department
            <select value={department} onChange={(e) => setDepartment(e.target.value)}>
              <option value="">Not set</option>
              {data.departments.map((d) => <option key={d.id} value={d.id}>{d.name}</option>)}
            </select>
          </label>
          {data.departments.length === 0 && <p className="muted small" style={{ margin: 0 }}>Add departments in HR to choose one here.</p>}
          <label className="small">Job (a sentence or two)
            <textarea rows={3} maxLength={500} value={job} onChange={(e) => setJob(e.target.value)} />
          </label>
          <p className="muted small" style={{ margin: 0 }}>What it may do is set in its limits, not here. Only members of the company can be owners.</p>
          <div className="row-actions"><button type="button" className="small primary" disabled={saving.busy} onClick={save}>Save profile</button></div>
        </div>
      ) : <p className="muted small" style={{ margin: 0 }}>Only owners and admins can change the profile.</p>}
    </div>
  );
}
