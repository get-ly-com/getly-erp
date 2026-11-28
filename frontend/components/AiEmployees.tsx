// AI employees and one workforce view (migration 3040).
// People (hr.employees) and AI employees (agents with an employee record) in one directory, org chart and
// per-department capacity. Each AI employee has a profile with goals, performance from its own records, its
// access, and pause / stop that really switch the agent off. Pending items can be handed to a person and back.
// Hides itself if the functions are not there yet, so the page is unchanged until the migration is applied.
import Link from 'next/link';
import { FormEvent, ReactNode, useEffect, useMemo, useState } from 'react';
import Drawer from '@/components/Drawer';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { count } from '@/lib/format';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/ai-employees.module.css';

type State = 'active' | 'paused' | 'stopped';
type Person = { id: string; name: string | null; job_title: string | null; department_id: string | null; manager_id: string | null; has_login: boolean; open: number | null; open_detail: Record<string, number> | null };
type Ai = {
  id: string; kind: 'team' | 'planning'; agent: string; agent_name: string; display_name: string; job_title: string | null; department_id: string | null;
  manager_employee_id: string | null; manager_ai_id: string | null; status: State; state: State; open: number; with_people: number; goal: string | null;
};
type People = {
  manager: boolean; departments: { id: string; name: string }[]; people: Person[]; ai: Ai[];
  catalog: { kind: 'team' | 'planning'; agent: string; name: string; hired: boolean }[];
  capacity: { department_id: string | null; name: string | null; people: number; ai: number; open_people: number | null; open_ai: number }[];
};

const STATE_TEXT: Record<State, string> = { active: 'Active', paused: 'Paused', stopped: 'Stopped' };
const OPEN_TEXT: Record<string, string> = { hr_tasks: 'HR tasks', close_tasks: 'month-end tasks', tickets: 'support tickets', project_tasks: 'project tasks', from_ai: 'items from AI' };

const aiName = (a: { display_name: string }) => `${a.display_name}`;
const AiBadge = () => <span className={s.aiBadge} title="This is an AI employee, not a person">AI</span>;

export default function AiEmployees() {
  const [data, setData] = useState<People | null>(null);
  const [hidden, setHidden] = useState(false);
  const [tab, setTab] = useState<'directory' | 'chart' | 'capacity'>('directory');
  const [show, setShow] = useState<'all' | 'people' | 'ai'>('all');
  const [search, setSearch] = useState('');
  const [openId, setOpenId] = useState<string | null>(null);
  const [editing, setEditing] = useState<{ id: string | null } | null>(null);

  const load = async () => {
    try {
      setData(await rpc<People>('core', 'ai_workforce_people'));
    } catch {
      setHidden(true);
    }
  };
  useEffect(() => { load(); }, []);

  const dept = useMemo(() => Object.fromEntries((data?.departments || []).map((d) => [d.id, d.name])), [data]);
  if (hidden || !data) return null;

  const q = search.trim().toLowerCase();
  const people = data.people.filter((p) => show !== 'ai' && (!q || `${p.name} ${p.job_title}`.toLowerCase().includes(q)));
  const ais = data.ai.filter((a) => show !== 'people' && (!q || `${a.display_name} ${a.job_title} ${a.agent_name}`.toLowerCase().includes(q)));

  return (
    <section className="stack" aria-labelledby="ai-emp-head">
      <div className={s.head}>
        <div>
          <h2 id="ai-emp-head">People and AI employees</h2>
          <p className="muted">Everyone who does work here, in one place. AI employees are marked <AiBadge /> and are agents, not people.</p>
        </div>
        {data.manager && <button type="button" className="primary" onClick={() => setEditing({ id: null })} disabled={data.catalog.every((c) => c.hired)}>Add AI employee</button>}
      </div>

      <div className="tabs" role="tablist" aria-label="Workforce view">
        {(['directory', 'chart', 'capacity'] as const).map((t) => (
          <button key={t} type="button" role="tab" aria-selected={tab === t} className={tab === t ? 'active' : ''} onClick={() => setTab(t)}>
            {t === 'directory' ? 'Directory' : t === 'chart' ? 'Org chart' : 'Capacity'}
          </button>
        ))}
      </div>

      {tab === 'directory' && (
        <>
          <div className={s.filters}>
            <input type="search" aria-label="Search people and AI employees" placeholder="Search by name or job" value={search} onChange={(e) => setSearch(e.target.value)} />
            {(['all', 'people', 'ai'] as const).map((v) => (
              <button key={v} type="button" className="small ghost" aria-pressed={show === v} onClick={() => setShow(v)}>
                {v === 'all' ? `All ${count(data.people.length + data.ai.length)}` : v === 'people' ? `People ${count(data.people.length)}` : `AI ${count(data.ai.length)}`}
              </button>
            ))}
          </div>
          {people.length + ais.length === 0 ? <p className="muted">No one matches.</p> : (
            <ul className={s.list}>
              {ais.map((a) => (
                <li key={a.id}>
                  <button type="button" className={s.row} onClick={() => setOpenId(a.id)} aria-label={`Open ${a.display_name}, AI employee`}>
                    <span className={s.who}><strong>{aiName(a)}</strong> <AiBadge /></span>
                    <span className="muted">{a.job_title || a.agent_name}{a.department_id ? ` · ${dept[a.department_id] || ''}` : ''}</span>
                    <span className={s.meta}><StateBadge state={a.state} /> {count(a.open)} waiting{a.with_people ? `, ${count(a.with_people)} with people` : ''}</span>
                  </button>
                </li>
              ))}
              {people.map((p) => (
                <li key={p.id}>
                  <div className={s.row}>
                    <span className={s.who}><strong>{p.name || 'Unnamed'}</strong></span>
                    <span className="muted">{p.job_title || 'No job title'}{p.department_id ? ` · ${dept[p.department_id] || ''}` : ''}</span>
                    {p.open != null && <span className={s.meta} title={openTitle(p)}>{count(p.open)} open{!p.has_login ? ' · no login, so only items from AI count' : ''}</span>}
                  </div>
                </li>
              ))}
            </ul>
          )}
        </>
      )}

      {tab === 'chart' && <OrgChart data={data} onOpen={setOpenId} />}

      {tab === 'capacity' && (
        <div className="table-wrap">
          <table>
            <caption className="muted">Open work right now. For people: HR tasks, month-end tasks, support tickets and project tasks assigned to their login, plus AI items handed to them. For AI employees: items they prepared that still wait for a decision.</caption>
            <thead><tr><th scope="col">Department</th><th scope="col" className="num">People</th><th scope="col" className="num">Open, people</th><th scope="col" className="num">Per person</th><th scope="col" className="num">AI employees</th><th scope="col" className="num">Waiting, AI</th></tr></thead>
            <tbody>
              {data.capacity.map((c) => (
                <tr key={c.department_id || 'none'}>
                  <th scope="row">{c.name || 'No department'}</th>
                  <td className="num">{count(c.people)}</td>
                  <td className="num">{c.open_people == null ? '–' : count(c.open_people)}</td>
                  <td className="num">{c.open_people == null || !c.people ? '–' : (c.open_people / c.people).toFixed(1)}</td>
                  <td className="num">{count(c.ai)}</td>
                  <td className="num">{count(c.open_ai)}</td>
                </tr>
              ))}
            </tbody>
          </table>
          {!data.manager && <p className="muted small">Open work for people is shown to owners and admins only.</p>}
        </div>
      )}

      {openId && <Profile id={openId} data={data} onClose={() => setOpenId(null)} onEdit={() => setEditing({ id: openId })} onChanged={load} />}
      {editing && <EditAi id={editing.id} data={data} onClose={() => setEditing(null)} onSaved={(id) => { setEditing(null); load(); if (id) setOpenId(id); }} />}
    </section>
  );
}

function openTitle(p: Person) {
  if (!p.open_detail) return undefined;
  const parts = Object.entries(p.open_detail).filter(([, v]) => Number(v) > 0).map(([k, v]) => `${v} ${OPEN_TEXT[k] || k}`);
  return parts.length ? parts.join(', ') : 'Nothing open';
}

function StateBadge({ state }: { state: State }) {
  return <span className={`badge ${state === 'active' ? 'good' : state === 'paused' ? 'warn' : ''}`}>{STATE_TEXT[state]}</span>;
}

// ---------- org chart: people and AI employees under their managers ----------

type Node = { key: string; label: ReactNode; sub: string; ai?: Ai; children: Node[] };

function OrgChart({ data, onOpen }: { data: People; onOpen: (id: string) => void }) {
  const roots = useMemo(() => {
    const nodes = new Map<string, Node>();
    data.people.forEach((p) => nodes.set(`h:${p.id}`, { key: `h:${p.id}`, label: p.name || 'Unnamed', sub: p.job_title || '', children: [] }));
    data.ai.forEach((a) => nodes.set(`a:${a.id}`, { key: `a:${a.id}`, label: a.display_name, sub: a.job_title || a.agent_name, ai: a, children: [] }));
    const top: Node[] = [];
    data.people.forEach((p) => {
      const parent = p.manager_id ? nodes.get(`h:${p.manager_id}`) : null;
      (parent ? parent.children : top).push(nodes.get(`h:${p.id}`)!);
    });
    data.ai.forEach((a) => {
      const parent = a.manager_employee_id ? nodes.get(`h:${a.manager_employee_id}`) : a.manager_ai_id ? nodes.get(`a:${a.manager_ai_id}`) : null;
      (parent ? parent.children : top).push(nodes.get(`a:${a.id}`)!);
    });
    return top;
  }, [data]);

  if (!roots.length) return <p className="muted">No people or AI employees yet.</p>;
  const render = (n: Node, depth: number): ReactNode => (
    <li key={n.key}>
      {n.ai ? (
        <button type="button" className={`${s.node} ${s.nodeAi}`} onClick={() => onOpen(n.ai!.id)} aria-label={`Open ${n.ai.display_name}, AI employee`}>
          <strong>{n.label}</strong> <AiBadge /> {n.ai.state !== 'active' && <StateBadge state={n.ai.state} />}
          <span className="muted">{n.sub}</span>
        </button>
      ) : (
        <div className={s.node}><strong>{n.label}</strong><span className="muted">{n.sub}</span></div>
      )}
      {n.children.length > 0 && depth < 30 && <ul className={s.tree}>{n.children.map((c) => render(c, depth + 1))}</ul>}
    </li>
  );
  return <ul className={`${s.tree} ${s.treeRoot}`} aria-label="Org chart">{roots.map((r) => render(r, 0))}</ul>;
}

// ---------- profile ----------

type Profile = {
  manager: boolean; days: number;
  employee: {
    id: string; kind: 'team' | 'planning'; agent: string; agent_name: string; display_name: string; job_title: string | null; department_id: string | null; department: string | null;
    manager_employee_id: string | null; manager_ai_id: string | null; manager_name: string | null; may_execute: boolean; goal: string | null;
    target_per_month: number | null; quality_min_pct: number | null; cost_cap_usd: number | null; cost_features: string[];
    status: State; state: State; status_changed_at: string | null; created_at: string;
  };
  agent: { responsibility: string | null; cadence: string | null; approval_rule: string | null; module: string | null };
  access: { reads: string[]; prepares: string[]; executes: { below: number | null; daily_actions: number | null; daily_spend: number | null } | null; execute_possible: boolean; needs_approval: boolean };
  performance: {
    made: number; open: number; approved_as_is: number; approved_after_changes: number | null; sent_back: number | null; rejected: number; expired: number;
    outcomes: { worked: number; partly: number | null; didnt: number }; failed_runs: number; runs: number | null; blocked: number; handed_to_people: number; handed_back: number;
  };
  cost: { period_usd: number; month_usd: number; linked: boolean } | null;
  goals: { made_30d: number; target_met: boolean | null; quality_pct: number | null; decided: number; quality_met: boolean | null; cost_met: boolean | null };
  items: { type: 'output' | 'planning'; id: string; title: string; created_at: string; link: string; handoff: { id: string; to_employee_id: string; to_name: string; at: string; note: string | null } | null }[];
  handoffs: { id: string; title: string; status: 'with_person' | 'returned' | 'done'; at: string; finished_at: string | null; to_name: string; note: string | null; finish_note: string | null }[];
};

function Profile({ id, data, onClose, onEdit, onChanged }: { id: string; data: People; onClose: () => void; onEdit: () => void; onChanged: () => void }) {
  const [p, setP] = useState<Profile | null>(null);
  const [days, setDays] = useState(90);
  const [handTo, setHandTo] = useState<Record<string, string>>({});
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setP(await rpc<Profile>('core', 'ai_employee_profile', { p_id: id, p_days: days }));
    } catch (err: any) {
      toast.error('Couldn’t open this AI employee', { detail: err.message });
      onClose();
    }
  };
  useEffect(() => { load(); }, [id, days]);

  const act = (fn: () => Promise<any>, done: string) => run(async () => {
    try {
      await fn();
      toast.success(done);
      await load();
      onChanged();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  const e = p?.employee;
  const setStatus = (status: State) => act(() => rpc('core', 'ai_employee_set_status', { p_id: id, p_status: status }),
    status === 'active' ? 'Running again' : status === 'paused' ? 'Paused. It won’t run until you resume it.' : 'Stopped. It won’t run and nothing it prepared can be carried out.');
  const handoff = (item: Profile['items'][number]) => {
    const to = handTo[item.id];
    if (!to) return toast.info('Pick a person first');
    act(() => rpc('core', 'ai_employee_handoff', { p_id: id, p_item_type: item.type, p_item_id: item.id, p_to_employee: to, p_note: null }), 'Handed to a person');
  };
  const finish = (handoffId: string, result: 'returned' | 'done') =>
    act(() => rpc('core', 'ai_handoff_finish', { p_handoff: handoffId, p_result: result, p_note: null }), result === 'returned' ? 'Given back to the AI employee' : 'Marked as done');

  const perf = p?.performance;
  const yesNo = (v: boolean | null, wait: string) => (v == null ? <span className="muted">{wait}</span> : v ? <span className="badge good">Met</span> : <span className="badge warn">Not met</span>);

  return (
    <Drawer open title={e ? <span>{e.display_name} <AiBadge /></span> : 'AI employee'} subtitle={e ? `${e.job_title || e.agent_name} · AI agent: ${e.agent_name}` : undefined} onClose={onClose} width={600}
      footer={p?.manager && e ? (
        <div className={s.actions}>
          {e.state !== 'active' && <button type="button" className="primary" onClick={() => setStatus('active')} disabled={busy}>Resume</button>}
          {e.state === 'active' && <button type="button" onClick={() => setStatus('paused')} disabled={busy}>Pause</button>}
          {e.state !== 'stopped' && <button type="button" className="ghost danger" onClick={() => setStatus('stopped')} disabled={busy}>Stop</button>}
          <button type="button" className="ghost" onClick={onEdit} disabled={busy}>Edit</button>
        </div>
      ) : undefined}>
      {!p || !e || !perf ? <p className="muted" role="status">Loading…</p> : (
        <div className="stack">
          <p className={s.notice}>This is an AI agent, not a person. These numbers describe its own work only. They are not compared with people and are not used for decisions about anyone’s job.</p>

          <section className={s.block}>
            <div className={s.blockHead}><h3>Job</h3><StateBadge state={e.state} /></div>
            {e.state !== e.status && <p className="muted small">Its switches were changed on another page, so it is now {STATE_TEXT[e.state].toLowerCase()}.</p>}
            <dl className={s.facts}>
              <dt>Department</dt><dd>{e.department || '–'}</dd>
              <dt>Manager</dt><dd>{e.manager_name || '–'}</dd>
              <dt>Does</dt><dd>{p.agent.responsibility || (p.agent.module ? `${p.agent.module}: ${e.agent_name}` : e.agent_name)}</dd>
              {p.agent.cadence && <><dt>Runs</dt><dd>{p.agent.cadence}</dd></>}
              {e.goal && <><dt>Goal</dt><dd>{e.goal}</dd></>}
            </dl>
          </section>

          <section className={s.block}>
            <h3>Access</h3>
            <dl className={s.facts}>
              <dt>Reads</dt><dd>{p.access.reads.length ? <code>{p.access.reads.join(', ')}</code> : 'The data of its own module'}</dd>
              <dt>Prepares</dt><dd>{p.access.prepares.length ? <code>{p.access.prepares.join(', ')}</code> : 'Reminders only'}</dd>
              <dt>Carries out</dt><dd>{p.access.executes ? `On its own below ${count(p.access.executes.below)} per item${p.access.executes.daily_actions != null ? `, up to ${count(p.access.executes.daily_actions)} a day` : ''}` : 'Nothing on its own'}</dd>
              <dt>Needs approval</dt><dd>{p.access.needs_approval ? 'Everything it prepares waits for a person' : 'Anything above its limit'}</dd>
            </dl>
            {p.access.execute_possible && !e.may_execute && <p className="muted small">It is not allowed to carry out work on its own, so its limits stay on “suggest only”.</p>}
            {p.access.execute_possible && e.may_execute && !p.access.executes && <p className="muted small">It may carry out work, but its limits are on “suggest only”. Set an amount on <Link href="/dashboard/brain/agents">Brain → Agents</Link> to let it.</p>}
          </section>

          <section className={s.block}>
            <h3>Goals</h3>
            <dl className={s.facts}>
              <dt>Prepared, last 30 days</dt><dd>{count(p.goals.made_30d)}{e.target_per_month ? ` of ${count(e.target_per_month)} ` : ' '}{e.target_per_month ? yesNo(p.goals.target_met, '') : <span className="muted">no target set</span>}</dd>
              <dt>Approved without changes</dt><dd>{p.goals.quality_pct == null ? '–' : `${p.goals.quality_pct}%`} of {count(p.goals.decided)} decided{e.quality_min_pct ? <> · bar {e.quality_min_pct}% {yesNo(p.goals.quality_met, 'needs 5 decisions first')}</> : ''}</dd>
              {p.cost && <><dt>AI cost this month</dt><dd>${p.cost.month_usd.toFixed(2)}{e.cost_cap_usd != null ? <> of ${Number(e.cost_cap_usd).toFixed(2)} {yesNo(p.goals.cost_met, '')}</> : ''}</dd></>}
            </dl>
          </section>

          <section className={s.block}>
            <div className={s.blockHead}>
              <h3>Its work</h3>
              <select aria-label="Period" value={days} onChange={(ev) => setDays(Number(ev.target.value))}>
                <option value={30}>Last 30 days</option><option value={90}>Last 90 days</option><option value={365}>Last year</option>
              </select>
            </div>
            <div className={s.numbers}>
              <Num n={perf.made} label="prepared" />
              <Num n={perf.approved_as_is} label="approved as is" />
              {perf.approved_after_changes != null && <Num n={perf.approved_after_changes} label="approved after removing lines" />}
              {perf.sent_back != null && <Num n={perf.sent_back} label="sent back for changes" />}
              <Num n={perf.rejected} label="turned down" />
              <Num n={perf.expired} label="expired undecided" />
              <Num n={perf.outcomes.worked} label="checked later: worked" />
              <Num n={perf.outcomes.didnt} label={e.kind === 'planning' ? 'checked later: no result' : 'checked later: didn’t work'} />
              <Num n={perf.handed_to_people} label="handed to people" />
              <Num n={perf.blocked} label="runs or actions blocked" />
              <Num n={perf.failed_runs} label={e.kind === 'team' ? 'runs that failed' : 'approved but failed'} />
              {perf.runs != null && <Num n={perf.runs} label="runs" />}
            </div>
            {p.cost && <p className="muted small">{p.cost.linked ? `AI cost in this period: $${p.cost.period_usd.toFixed(2)} (from metered model calls).` : 'This agent runs on rules and makes no model calls, so it has no AI cost. Link AI features under Edit if it uses any.'}</p>}
          </section>

          <section className={s.block}>
            <h3>Waiting for a decision</h3>
            {!p.items.length ? <p className="muted">Nothing waiting.</p> : (
              <ul className={s.items}>
                {p.items.map((it) => (
                  <li key={it.id} className={s.item}>
                    <div className={s.blockHead}>
                      <strong>{it.title}</strong>
                      <span className="muted small">{formatDate(it.created_at)}</span>
                    </div>
                    {it.handoff ? (
                      <div className={s.actions}>
                        <span className="small">With {it.handoff.to_name || 'a person'} since {formatDate(it.handoff.at)}</span>
                        <button type="button" className="small ghost" onClick={() => finish(it.handoff!.id, 'returned')} disabled={busy}>Give back to AI</button>
                        <button type="button" className="small ghost" onClick={() => finish(it.handoff!.id, 'done')} disabled={busy}>Mark done</button>
                      </div>
                    ) : (
                      <div className={s.actions}>
                        <Link href={it.link} className="button small ghost always">Open</Link>
                        {p.manager && (
                          <>
                            <select aria-label={`Hand ${it.title} to`} value={handTo[it.id] || ''} onChange={(ev) => setHandTo({ ...handTo, [it.id]: ev.target.value })}>
                              <option value="">Hand to a person…</option>
                              {data.people.map((h) => <option key={h.id} value={h.id}>{h.name || 'Unnamed'}{h.job_title ? `, ${h.job_title}` : ''}</option>)}
                            </select>
                            <button type="button" className="small" onClick={() => handoff(it)} disabled={busy || !handTo[it.id]}>Hand over</button>
                          </>
                        )}
                      </div>
                    )}
                  </li>
                ))}
              </ul>
            )}
            {e.state !== 'active' && p.items.length > 0 && <p className="muted small">While it is {STATE_TEXT[e.state].toLowerCase()}, its proposals can’t be approved. Hand them to a person to deal with by hand, or resume it.</p>}
          </section>

          {p.handoffs.length > 0 && (
            <section className={s.block}>
              <h3>Recent hand-offs</h3>
              <ul className={s.items}>
                {p.handoffs.map((h) => (
                  <li key={h.id} className="small">
                    {h.title} → {h.to_name || 'a person'}, {formatDate(h.at)} · {h.status === 'with_person' ? 'with them now' : h.status === 'returned' ? `given back ${formatDate(h.finished_at)}` : `done ${formatDate(h.finished_at)}`}
                  </li>
                ))}
              </ul>
            </section>
          )}
        </div>
      )}
    </Drawer>
  );
}

function Num({ n, label }: { n: number | null; label: string }) {
  return <div><b>{n == null ? '–' : count(n)}</b><span>{label}</span></div>;
}

// ---------- add / edit ----------

function EditAi({ id, data, onClose, onSaved }: { id: string | null; data: People; onClose: () => void; onSaved: (id: string | null) => void }) {
  const current = id ? data.ai.find((a) => a.id === id) : null;
  const free = data.catalog.filter((c) => !c.hired);
  const [agent, setAgent] = useState(free[0] ? `${free[0].kind}:${free[0].agent}` : '');
  const [form, setForm] = useState({
    display_name: current?.display_name || '', job_title: current?.job_title || '', department_id: current?.department_id || '',
    manager: current?.manager_employee_id ? `h:${current.manager_employee_id}` : current?.manager_ai_id ? `a:${current.manager_ai_id}` : '',
    goal: current?.goal || '', target_per_month: '', quality_min_pct: '', cost_cap_usd: '', cost_features: '', may_execute: false
  });
  const [loaded, setLoaded] = useState(!id);
  const [canExecute, setCanExecute] = useState(false);
  const { busy, run } = useSubmit();

  // Fields not in the directory list come from the profile.
  useEffect(() => {
    if (!id) return;
    rpc<Profile>('core', 'ai_employee_profile', { p_id: id, p_days: 30 }).then((p) => {
      setForm((f) => ({
        ...f, target_per_month: p.employee.target_per_month ? String(p.employee.target_per_month) : '', quality_min_pct: p.employee.quality_min_pct ? String(p.employee.quality_min_pct) : '',
        cost_cap_usd: p.employee.cost_cap_usd != null ? String(p.employee.cost_cap_usd) : '', cost_features: (p.employee.cost_features || []).join(', '), may_execute: p.employee.may_execute
      }));
      setCanExecute(p.access.execute_possible);
      setLoaded(true);
    }).catch((err: any) => { toast.error(err.message); onClose(); });
  }, [id]);

  const [kind, code] = agent.split(':');
  const executeAllowed = id ? canExecute : kind === 'planning' && ['collections', 'purchasing', 'banking', 'triage', 'bills', 'stock'].includes(code);
  const set = (k: keyof typeof form, v: any) => setForm({ ...form, [k]: v });

  const save = (ev: FormEvent) => {
    ev.preventDefault();
    run(async () => {
      const payload: Record<string, any> = {
        display_name: form.display_name.trim() || (free.find((c) => `${c.kind}:${c.agent}` === agent)?.name ?? current?.display_name),
        job_title: form.job_title, department_id: form.department_id || null,
        manager_employee_id: form.manager.startsWith('h:') ? form.manager.slice(2) : null,
        manager_ai_id: form.manager.startsWith('a:') ? form.manager.slice(2) : null,
        goal: form.goal, target_per_month: form.target_per_month || null, quality_min_pct: form.quality_min_pct || null,
        cost_cap_usd: form.cost_cap_usd || null, cost_features: form.cost_features.split(',').map((x) => x.trim()).filter(Boolean)
      };
      if (executeAllowed) payload.may_execute = form.may_execute;
      if (!id) { payload.kind = kind; payload.agent = code; }
      try {
        const r: any = await rpc('core', 'ai_employee_save', { p_id: id, p_data: payload });
        toast.success(id ? 'Saved' : 'AI employee added');
        onSaved(r?.id || id);
      } catch (err: any) {
        toast.error('Couldn’t save', { detail: err.message });
      }
    });
  };

  return (
    <Modal title={id ? 'Edit AI employee' : 'Add AI employee'} onClose={onClose}>
      {!loaded ? <p className="muted" role="status">Loading…</p> : (
        <form className="stack" onSubmit={save}>
          {!id && (
            <label>Agent
              <select value={agent} onChange={(ev) => setAgent(ev.target.value)} required>
                <optgroup label="AI team">{free.filter((c) => c.kind === 'team').map((c) => <option key={c.agent} value={`team:${c.agent}`}>{c.name}</option>)}</optgroup>
                <optgroup label="Brain agents">{free.filter((c) => c.kind === 'planning').map((c) => <option key={c.agent} value={`planning:${c.agent}`}>{c.name}</option>)}</optgroup>
              </select>
            </label>
          )}
          <div className="form-grid">
            <label>Name <span className="muted">(always shown with an AI label)</span>
              <input maxLength={80} placeholder={free.find((c) => `${c.kind}:${c.agent}` === agent)?.name || ''} value={form.display_name} onChange={(ev) => set('display_name', ev.target.value)} />
            </label>
            <label>Job title
              <input maxLength={80} placeholder="e.g. Purchasing assistant" value={form.job_title} onChange={(ev) => set('job_title', ev.target.value)} />
            </label>
            <label>Department
              <select value={form.department_id} onChange={(ev) => set('department_id', ev.target.value)}>
                <option value="">None</option>
                {data.departments.map((d) => <option key={d.id} value={d.id}>{d.name}</option>)}
              </select>
            </label>
            <label>Manager
              <select value={form.manager} onChange={(ev) => set('manager', ev.target.value)}>
                <option value="">None</option>
                <optgroup label="People">{data.people.map((h) => <option key={h.id} value={`h:${h.id}`}>{h.name || 'Unnamed'}</option>)}</optgroup>
                <optgroup label="AI employees">{data.ai.filter((a) => a.id !== id).map((a) => <option key={a.id} value={`a:${a.id}`}>{a.display_name} (AI)</option>)}</optgroup>
              </select>
            </label>
          </div>
          <label>Goal
            <input maxLength={300} placeholder="e.g. Keep every item above its reorder point" value={form.goal} onChange={(ev) => set('goal', ev.target.value)} />
          </label>
          <div className="form-grid">
            <label>Items a month <span className="muted">(target)</span>
              <input type="number" min={1} max={10000} value={form.target_per_month} onChange={(ev) => set('target_per_month', ev.target.value)} />
            </label>
            <label>Approved without changes <span className="muted">(at least %)</span>
              <input type="number" min={1} max={100} value={form.quality_min_pct} onChange={(ev) => set('quality_min_pct', ev.target.value)} />
            </label>
            <label>AI cost limit a month <span className="muted">(USD)</span>
              <input type="number" min={0} step="0.01" value={form.cost_cap_usd} onChange={(ev) => set('cost_cap_usd', ev.target.value)} />
            </label>
          </div>
          <label>AI features it uses <span className="muted">(comma separated, from Settings → AI usage; leave empty for rules only)</span>
            <input maxLength={600} placeholder="e.g. bank_matching" value={form.cost_features} onChange={(ev) => set('cost_features', ev.target.value)} />
          </label>
          {executeAllowed ? (
            <label className={s.check}>
              <input type="checkbox" checked={form.may_execute} onChange={(ev) => set('may_execute', ev.target.checked)} />
              May carry out work on its own, within the limits set on Brain → Agents. Unticked, its limits are kept on “suggest only”.
            </label>
          ) : <p className="muted small">This agent only prepares work. A person always approves it.</p>}
          <div className={s.actions}>
            <button type="submit" className="primary" disabled={busy || (!id && !agent)}>{id ? 'Save' : 'Add'}</button>
            <button type="button" className="ghost" onClick={onClose}>Cancel</button>
          </div>
        </form>
      )}
    </Modal>
  );
}
