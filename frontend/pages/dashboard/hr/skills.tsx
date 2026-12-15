import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { confirmDialog } from '@/components/ConfirmDialog';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Skills: the company's list of skills by category, what level each person has, and what each role needs.
// Everyone rates their own skills; HR managers keep the list, confirm levels and set role needs.
export default function Skills() {
  return <AppShell><SkillsApp /></AppShell>;
}

type Skill = { id: string; name: string; category: string; parent_id: string | null; description: string | null; is_active: boolean; people: number };
type Need = { skill_id: string; level: number; must_have: boolean };
type Role = { id: string; title: string; skills_text: string[]; needs: Need[] };
type Held = { skill_id: string; level: number; confirmed: boolean };
type Person = { id: string; name: string; job_title: string | null; skills: Held[] };
type Data = { is_manager: boolean; my_employee_id: string | null; skills: Skill[]; roles: Role[]; people: Person[] };

const LEVELS = ['', '1 Beginner', '2 Some experience', '3 Capable', '4 Strong', '5 Expert'];

function SkillsApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [view, setView] = useState('mine');
  const [skillForm, setSkillForm] = useState<any | null>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try { setData(await rpc<Data>('hr', 'skills_overview')); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const act = (fn: () => Promise<any>, done: string) => run(async () => {
    try { await fn(); toast.success(done); await load(); return true; }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); return false; }
  });

  if (!data) return <div className="stack"><HrNav />{error ? <ErrorNotice title="Could not open skills" message={error} onRetry={load} /> : <><SkeletonStats count={3} /><SkeletonTable rows={5} columns={4} /></>}</div>;

  const saveSkill = async (e: FormEvent) => {
    e.preventDefault();
    if (await act(() => rpc('hr', 'skill_save', { p_data: skillForm }), skillForm.id ? 'Skill saved' : 'Skill added')) setSkillForm(null);
  };
  const views = [{ value: 'mine', label: 'My skills' }, { value: 'list', label: 'Skill list' },
    ...(data.is_manager ? [{ value: 'people', label: 'People' }, { value: 'roles', label: 'What roles need' }] : [])];

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <h1>Skills</h1>
          <p className="muted">One list of skills for the company, what level each person has, and what each role needs. Levels run from 1 (beginner) to 5 (expert).</p>
        </div>
        {data.is_manager && (
          <div className="actions">
            <button className="ghost" disabled={busy} onClick={() => act(() => rpc('hr', 'skills_fill_from_roles'), 'Skills copied from role profiles')}>Fill from role profiles</button>
            <button className="primary" onClick={() => setSkillForm({ name: '', category: '', parent_id: '', description: '' })}>Add skill</button>
          </div>
        )}
      </div>

      <div className="stats">
        <div className="card"><div className="stat-label">Skills in the list</div><div className="stat-value">{data.skills.filter((s) => s.is_active).length}</div></div>
        <div className="card"><div className="stat-label">Categories</div><div className="stat-value">{new Set(data.skills.map((s) => s.category)).size}</div></div>
        <div className="card"><div className="stat-label">Roles with skills set</div><div className="stat-value">{data.roles.filter((r) => r.needs.length).length} / {data.roles.length}</div></div>
      </div>

      <Segmented label="View" value={view} onChange={(v: string) => setView(v)} options={views} />

      {data.skills.length === 0 ? (
        <div className="card"><EmptyState icon="team" title="No skills yet" line={data.is_manager ? 'Add skills one by one, or fill the list from the skills typed on your role profiles.' : 'HR has not set up the skill list yet.'} /></div>
      ) : view === 'list' ? (
        <SkillList data={data} busy={busy} onEdit={(s) => setSkillForm({ ...s, parent_id: s.parent_id || '', description: s.description || '' })}
          onDelete={async (s) => { if (await confirmDialog(`Delete the skill "${s.name}"? It is removed from every person and role.`)) act(() => rpc('hr', 'skill_delete', { p_id: s.id }), 'Skill deleted'); }} />
      ) : view === 'people' ? (
        <PeopleGrid data={data} busy={busy} act={act} />
      ) : view === 'roles' ? (
        <RoleNeeds data={data} busy={busy} act={act} />
      ) : (
        <MySkills data={data} busy={busy} act={act} />
      )}

      {skillForm && (
        <Modal title={skillForm.id ? 'Edit skill' : 'Add skill'} onClose={() => setSkillForm(null)}>
          <form className="stack" onSubmit={saveSkill}>
            <label>Skill name<input required maxLength={80} value={skillForm.name} onChange={(e) => setSkillForm({ ...skillForm, name: e.target.value })} placeholder="e.g. Bookkeeping" /></label>
            <label>Category<input maxLength={60} value={skillForm.category} onChange={(e) => setSkillForm({ ...skillForm, category: e.target.value })} placeholder="e.g. Finance" /></label>
            <label>Part of a broader skill
              <select value={skillForm.parent_id} onChange={(e) => setSkillForm({ ...skillForm, parent_id: e.target.value })}>
                <option value="">None</option>
                {data.skills.filter((s) => s.id !== skillForm.id).map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}
              </select>
            </label>
            <label>What it means<textarea maxLength={500} rows={2} value={skillForm.description} onChange={(e) => setSkillForm({ ...skillForm, description: e.target.value })} /></label>
            <div className="actions"><button type="button" className="ghost" onClick={() => setSkillForm(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}

type Act = (fn: () => Promise<any>, done: string) => Promise<boolean | undefined>;

function SkillList({ data, busy, onEdit, onDelete }: { data: Data; busy: boolean; onEdit: (s: Skill) => void; onDelete: (s: Skill) => void }) {
  const byCat = useMemo(() => {
    const map: Record<string, Skill[]> = {};
    data.skills.forEach((s) => { (map[s.category] = map[s.category] || []).push(s); });
    return Object.entries(map);
  }, [data.skills]);
  const nameOf = (id: string | null) => data.skills.find((s) => s.id === id)?.name;
  return (
    <>
      {byCat.map(([cat, list]) => (
        <section key={cat} className="card stack" aria-label={cat}>
          <h2 style={{ margin: 0 }}>{cat}</h2>
          <div className="table-wrap">
            <table>
              <thead><tr><th>Skill</th><th>Part of</th><th>What it means</th><th className="num">People</th>{data.is_manager && <th />}</tr></thead>
              <tbody>
                {list.map((s) => (
                  <tr key={s.id} className={s.is_active ? '' : 'muted'}>
                    <td>{s.name}</td><td>{nameOf(s.parent_id) || '—'}</td><td className="small">{s.description || '—'}</td><td className="num">{s.people}</td>
                    {data.is_manager && <td className="num"><button className="ghost small" onClick={() => onEdit(s)}>Edit</button><button className="ghost small" disabled={busy} onClick={() => onDelete(s)}>Delete</button></td>}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </section>
      ))}
    </>
  );
}

function MySkills({ data, busy, act }: { data: Data; busy: boolean; act: Act }) {
  const me = data.people.find((p) => p.id === data.my_employee_id);
  const [skill, setSkill] = useState('');
  const [level, setLevel] = useState('3');
  if (!me) return <div className="card"><EmptyState icon="team" title="No staff record linked" line="Your login is not linked to a staff record yet. Ask HR to link it." /></div>;
  const held = Object.fromEntries(me.skills.map((h) => [h.skill_id, h]));
  const add = (e: FormEvent) => {
    e.preventDefault();
    if (!skill) return;
    act(() => rpc('hr', 'employee_skill_save', { p_employee: me.id, p_skill: skill, p_level: Number(level), p_confirmed: false }), 'Skill saved').then(() => setSkill(''));
  };
  return (
    <section className="card stack" aria-label="My skills">
      <form className="actions" onSubmit={add}>
        <select aria-label="Skill" value={skill} onChange={(e) => setSkill(e.target.value)}>
          <option value="">Pick a skill…</option>
          {data.skills.filter((s) => s.is_active && !held[s.id]).map((s) => <option key={s.id} value={s.id}>{s.category} · {s.name}</option>)}
        </select>
        <select aria-label="Level" value={level} onChange={(e) => setLevel(e.target.value)}>{[1, 2, 3, 4, 5].map((l) => <option key={l} value={l}>{LEVELS[l]}</option>)}</select>
        <button className="primary" disabled={busy || !skill}>Add</button>
      </form>
      {me.skills.length === 0 ? <p className="muted small">You have not added any skills yet.</p> : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Skill</th><th>Level</th><th>Confirmed by a manager</th><th /></tr></thead>
            <tbody>
              {me.skills.map((h) => {
                const s = data.skills.find((x) => x.id === h.skill_id);
                return (
                  <tr key={h.skill_id}>
                    <td>{s?.name}</td>
                    <td><select aria-label={`Level for ${s?.name}`} value={h.level} disabled={busy} onChange={(e) => act(() => rpc('hr', 'employee_skill_save', { p_employee: me.id, p_skill: h.skill_id, p_level: Number(e.target.value), p_confirmed: false }), 'Level saved')}>{[1, 2, 3, 4, 5].map((l) => <option key={l} value={l}>{LEVELS[l]}</option>)}</select></td>
                    <td>{h.confirmed ? <span className="badge done">Confirmed</span> : <span className="muted small">Self-rated</span>}</td>
                    <td className="num"><button className="ghost small" disabled={busy} onClick={() => act(() => rpc('hr', 'employee_skill_remove', { p_employee: me.id, p_skill: h.skill_id }), 'Skill removed')}>Remove</button></td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}
    </section>
  );
}

function PeopleGrid({ data, busy, act }: { data: Data; busy: boolean; act: Act }) {
  const [personId, setPersonId] = useState(data.people[0]?.id || '');
  const person = data.people.find((p) => p.id === personId);
  const held = Object.fromEntries((person?.skills || []).map((h) => [h.skill_id, h]));
  const save = (skillId: string, level: number, confirmed: boolean) =>
    act(() => rpc('hr', 'employee_skill_save', { p_employee: personId, p_skill: skillId, p_level: level, p_confirmed: confirmed }), 'Saved');
  if (!data.people.length) return <div className="card"><EmptyState icon="team" title="No active staff" line="Add people in HR first." /></div>;
  return (
    <section className="card stack" aria-label="People's skills">
      <label>Person
        <select value={personId} onChange={(e) => setPersonId(e.target.value)}>
          {data.people.map((p) => <option key={p.id} value={p.id}>{p.name}{p.job_title ? ` · ${p.job_title}` : ''} ({p.skills.length})</option>)}
        </select>
      </label>
      <div className="table-wrap">
        <table>
          <thead><tr><th>Skill</th><th>Level</th><th>Confirmed</th><th /></tr></thead>
          <tbody>
            {data.skills.filter((s) => s.is_active || held[s.id]).map((s) => {
              const h = held[s.id];
              return (
                <tr key={s.id}>
                  <td>{s.name}<span className="muted small" style={{ display: 'block' }}>{s.category}</span></td>
                  <td><select aria-label={`Level for ${s.name}`} value={h?.level || 0} disabled={busy}
                    onChange={(e) => { const l = Number(e.target.value); if (l === 0) act(() => rpc('hr', 'employee_skill_remove', { p_employee: personId, p_skill: s.id }), 'Removed'); else save(s.id, l, h?.confirmed || false); }}>
                    <option value={0}>Not held</option>{[1, 2, 3, 4, 5].map((l) => <option key={l} value={l}>{LEVELS[l]}</option>)}
                  </select></td>
                  <td>{h ? (h.confirmed ? <span className="badge done">Confirmed</span> : <span className="muted small">Self-rated</span>) : '—'}</td>
                  <td className="num">{h && !h.confirmed && <button className="ghost small" disabled={busy} onClick={() => save(s.id, h.level, true)}>Confirm</button>}</td>
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>
    </section>
  );
}

function RoleNeeds({ data, busy, act }: { data: Data; busy: boolean; act: Act }) {
  const [roleId, setRoleId] = useState(data.roles[0]?.id || '');
  const role = data.roles.find((r) => r.id === roleId);
  if (!role) return <div className="card"><EmptyState icon="team" title="No role profiles yet" line="Write role profiles under Roles and job descriptions first." /></div>;
  const needs = Object.fromEntries(role.needs.map((n) => [n.skill_id, n]));
  const set = (skillId: string, level: number, must: boolean) =>
    act(() => rpc('hr', 'role_skill_save', { p_role: role.id, p_skill: skillId, p_level: level || 1, p_must: must, p_remove: level === 0 }), 'Saved');
  return (
    <section className="card stack" aria-label="What roles need">
      <label>Role
        <select value={roleId} onChange={(e) => setRoleId(e.target.value)}>
          {data.roles.map((r) => <option key={r.id} value={r.id}>{r.title} ({r.needs.length} skills)</option>)}
        </select>
      </label>
      {role.skills_text.length > 0 && <p className="muted small">Written on the role profile: {role.skills_text.join(', ')}</p>}
      <div className="table-wrap">
        <table>
          <thead><tr><th>Skill</th><th>Level needed</th><th>Must have</th></tr></thead>
          <tbody>
            {data.skills.filter((s) => s.is_active || needs[s.id]).map((s) => {
              const n = needs[s.id];
              return (
                <tr key={s.id}>
                  <td>{s.name}<span className="muted small" style={{ display: 'block' }}>{s.category}</span></td>
                  <td><select aria-label={`Level needed for ${s.name}`} value={n?.level || 0} disabled={busy} onChange={(e) => set(s.id, Number(e.target.value), n?.must_have ?? true)}>
                    <option value={0}>Not needed</option>{[1, 2, 3, 4, 5].map((l) => <option key={l} value={l}>{LEVELS[l]}</option>)}
                  </select></td>
                  <td>{n ? <input type="checkbox" aria-label={`${s.name} is a must-have`} checked={n.must_have} disabled={busy} onChange={(e) => set(s.id, n.level, e.target.checked)} /> : '—'}</td>
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>
    </section>
  );
}
