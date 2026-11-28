import { ReactElement, useCallback, useEffect, useMemo, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';

// Who each AI agent reports to, and the tasks people hand them. A lead agent only orchestrates and
// advises; the named human owner stays accountable. A task is done only when it points at a real
// proposal or output and an owner or admin accepts it. Hidden when brain.workforce_org isn't there.

type OrgAgent = {
  agent: string; family: 'brain' | 'workforce'; name: string; lead_agent: string | null; is_default: boolean;
  reports: number; owner_user: string | null; owner_email: string | null; open_tasks: number;
};
type Org = { role: string; can_edit: boolean; agents: OrgAgent[] };
type Task = {
  id: string; parent_id: string | null; agent: string; objective: string; required_output: string; deadline: string | null;
  acceptance: string[]; permission: 'read' | 'prepare' | 'execute' | 'approve'; status: 'open' | 'submitted' | 'done' | 'rejected' | 'cancelled';
  evidence_kind: 'proposal' | 'output' | null; evidence_id: string | null; evidence_title: string | null; decision_note: string | null; overdue: boolean;
};
type TaskList = { can_decide: boolean; tasks: Task[] };

const STATUS: Record<Task['status'], string> = { open: 'Open', submitted: 'Evidence waiting', done: 'Done', rejected: 'Sent back', cancelled: 'Cancelled' };

export default function AgentOrg() {
  const [org, setOrg] = useState<Org | null>(null);
  const [list, setList] = useState<TaskList | null>(null);
  const [hidden, setHidden] = useState(false);
  const [view, setView] = useState<'org' | 'tasks'>('org');

  const load = useCallback(async () => {
    try {
      const [o, t] = await Promise.all([rpc<Org>('brain', 'workforce_org'), rpc<TaskList>('brain', 'agent_tasks_list', { p_status: null })]);
      setOrg(o); setList(t);
    } catch { setHidden(true); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const byLead = useMemo(() => {
    const m = new Map<string, OrgAgent[]>();
    (org?.agents || []).forEach((a) => { const k = a.lead_agent || ''; m.set(k, [...(m.get(k) || []), a]); });
    return m;
  }, [org]);
  const names = useMemo(() => new Map((org?.agents || []).map((a) => [a.agent, a.name])), [org]);

  if (hidden || !org || !list) return null;

  const setLead = async (agent: string, lead: string) => {
    try {
      await rpc('brain', 'set_agent_reports_to', lead === '__default' ? { p_agent: agent, p_lead: null, p_reset: true } : { p_agent: agent, p_lead: lead || null });
      toast.success('Reporting line saved'); load();
    } catch (e: any) { toast.error(e?.message || 'Could not save'); }
  };

  const node = (a: OrgAgent, depth: number): ReactElement => (
    <li key={a.agent} style={{ marginLeft: depth ? 16 : 0 }}>
      <div className="row-actions" style={{ alignItems: 'center', gap: 8, padding: '4px 0' }}>
        <strong>{a.name}</strong>
        {a.reports > 0 && <span className="badge">Lead (orchestration and advice)</span>}
        <span className="muted small">{a.owner_email ? `Owner: ${a.owner_email}` : 'No human owner'}{a.open_tasks ? ` · ${a.open_tasks} open tasks` : ''}</span>
        {org.can_edit && (
          <select aria-label={`${a.name} reports to`} value={a.is_default ? '__default' : (a.lead_agent || '')} onChange={(e) => setLead(a.agent, e.target.value)}>
            <option value="__default">Default{a.is_default ? ` (${a.lead_agent ? names.get(a.lead_agent) : 'its human owner'})` : ''}</option>
            <option value="">Its human owner</option>
            {org.agents.filter((x) => x.agent !== a.agent).map((x) => <option key={x.agent} value={x.agent}>{x.name}</option>)}
          </select>
        )}
      </div>
      {(byLead.get(a.agent) || []).length > 0 && <ul style={{ listStyle: 'none', paddingLeft: 0 }}>{(byLead.get(a.agent) || []).map((c) => node(c, depth + 1))}</ul>}
    </li>
  );

  return (
    <Card title="Workforce org and tasks" aside={
      <span className="row-actions" role="group" aria-label="View">
        <button type="button" className={`small ${view === 'org' ? 'primary' : 'ghost'}`} aria-pressed={view === 'org'} onClick={() => setView('org')}>Reporting lines</button>
        <button type="button" className={`small ${view === 'tasks' ? 'primary' : 'ghost'}`} aria-pressed={view === 'tasks'} onClick={() => setView('tasks')}>Tasks ({list.tasks.filter((t) => t.status !== 'done' && t.status !== 'cancelled').length})</button>
      </span>
    }>
      {view === 'org' ? (
        <>
          <p className="muted small" style={{ marginTop: 0 }}>
            A lead agent groups and hands work to the agents under it. It has no authority of its own; the named person who owns each agent answers for it.
            {org.can_edit ? ' Change a line with its menu; loops are refused.' : ''}
          </p>
          <ul style={{ listStyle: 'none', paddingLeft: 0 }}>{(byLead.get('') || []).map((a) => node(a, 0))}</ul>
        </>
      ) : (
        <Tasks list={list} org={org} names={names} onChanged={load} />
      )}
    </Card>
  );
}

function Tasks({ list, org, names, onChanged }: { list: TaskList; org: Org; names: Map<string, string>; onChanged: () => void }) {
  const [agent, setAgent] = useState('');
  const [objective, setObjective] = useState('');
  const [output, setOutput] = useState('');
  const [criteria, setCriteria] = useState('');
  const [permission, setPermission] = useState<Task['permission']>('prepare');
  const [deadline, setDeadline] = useState('');
  const [parent, setParent] = useState('');
  const [busy, setBusy] = useState(false);

  const run = async (fn: () => Promise<unknown>, ok: string) => {
    setBusy(true);
    try { await fn(); toast.success(ok); onChanged(); return true; } catch (e: any) { toast.error(e?.message || 'Could not save'); return false; } finally { setBusy(false); }
  };

  const create = async () => {
    const acceptance = criteria.split('\n').map((s) => s.trim()).filter(Boolean);
    const ok = await run(() => rpc('brain', 'create_agent_task', {
      p_agent: agent, p_objective: objective, p_required_output: output, p_inputs: {}, p_deadline: deadline ? new Date(deadline).toISOString() : null,
      p_depends_on: [], p_acceptance: acceptance, p_permission: permission, p_parent: parent || null,
    }), parent ? 'Task delegated' : 'Task created');
    if (ok) { setObjective(''); setOutput(''); setCriteria(''); setParent(''); }
  };
  const attach = (t: Task) => {
    const kind = window.prompt('Evidence type: proposal or output', 'proposal');
    if (!kind) return;
    const id = window.prompt(`Id of the ${kind} that fulfils this task`);
    if (!id) return;
    run(() => rpc('brain', 'attach_task_evidence', { p_task: t.id, p_kind: kind.trim(), p_ref: id.trim(), p_note: null }), 'Evidence attached');
  };
  const decide = (t: Task, accept: boolean) => {
    const note = accept ? null : window.prompt('Why is it sent back?');
    if (!accept && !note) return;
    run(() => rpc('brain', 'decide_agent_task', { p_task: t.id, p_accept: accept, p_note: note }), accept ? 'Task accepted' : 'Task sent back');
  };
  const openParents = list.tasks.filter((t) => t.status === 'open' || t.status === 'rejected');

  return (
    <>
      <p className="muted small" style={{ marginTop: 0 }}>
        A task is done only when it points at a real proposal or output from that agent (or one under it) and an owner or admin accepts it. Agents never accept their own tasks.
      </p>
      {list.tasks.length === 0 ? <p className="muted">No tasks yet.</p> : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Agent</th><th>Objective</th><th>Permission</th><th>Deadline</th><th>Status</th><th>Evidence</th><th /></tr></thead>
            <tbody>
              {list.tasks.map((t) => (
                <tr key={t.id}>
                  <td>{names.get(t.agent) || t.agent}{t.parent_id && <div className="muted small">Delegated</div>}</td>
                  <td>{t.objective}<div className="muted small">Output: {t.required_output}</div>
                    {t.acceptance.length > 0 && <ul className="muted small" style={{ margin: 0 }}>{t.acceptance.map((c, i) => <li key={i}>{c}</li>)}</ul>}</td>
                  <td>{t.permission}</td>
                  <td className={t.overdue ? 'badge inactive' : 'muted small'}>{t.deadline ? new Date(t.deadline).toLocaleDateString() : '–'}</td>
                  <td>{STATUS[t.status]}{t.decision_note && <div className="muted small">{t.decision_note}</div>}</td>
                  <td className="muted small">{t.evidence_id ? `${t.evidence_kind}: ${t.evidence_title || t.evidence_id}` : '–'}</td>
                  <td>
                    {list.can_decide && ['open', 'submitted', 'rejected'].includes(t.status) && (
                      <span className="row-actions">
                        <button type="button" className="small ghost" disabled={busy} onClick={() => attach(t)}>Attach evidence</button>
                        {t.status === 'submitted' && <>
                          <button type="button" className="small primary" disabled={busy} onClick={() => decide(t, true)}>Accept</button>
                          <button type="button" className="small ghost" disabled={busy} onClick={() => decide(t, false)}>Send back</button>
                        </>}
                      </span>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {list.can_decide && (
        <form onSubmit={(e) => { e.preventDefault(); create(); }} style={{ display: 'grid', gap: 8, marginTop: 12 }}>
          <strong>New task</strong>
          <label>Delegate from (optional)
            <select value={parent} onChange={(e) => setParent(e.target.value)}>
              <option value="">No parent: given by a person</option>
              {openParents.map((t) => <option key={t.id} value={t.id}>{names.get(t.agent) || t.agent}: {t.objective}</option>)}
            </select>
          </label>
          <label>Agent
            <select required value={agent} onChange={(e) => setAgent(e.target.value)}>
              <option value="">Choose</option>
              {org.agents.map((a) => <option key={a.agent} value={a.agent}>{a.name}</option>)}
            </select>
          </label>
          <label>Objective<input required minLength={3} maxLength={500} value={objective} onChange={(e) => setObjective(e.target.value)} /></label>
          <label>Required output<input required minLength={3} maxLength={500} value={output} onChange={(e) => setOutput(e.target.value)} /></label>
          <label>Acceptance criteria (one per line)<textarea required rows={3} value={criteria} onChange={(e) => setCriteria(e.target.value)} /></label>
          <label>Permission
            <select value={permission} onChange={(e) => setPermission(e.target.value as Task['permission'])}>
              <option value="read">Read</option><option value="prepare">Prepare</option><option value="execute">Execute</option><option value="approve">Approve (a person still decides)</option>
            </select>
          </label>
          <label>Deadline<input type="date" value={deadline} onChange={(e) => setDeadline(e.target.value)} /></label>
          <div><button type="submit" className="primary" disabled={busy}>{parent ? 'Delegate' : 'Create task'}</button></div>
        </form>
      )}
    </>
  );
}
