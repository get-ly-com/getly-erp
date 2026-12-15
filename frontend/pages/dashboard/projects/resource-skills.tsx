import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import Segmented from '@/components/ui/Segmented';

export default function ResourceSkills() {
  return <AppShell><SkillsApp /></AppShell>;
}

type Skill = { skill: string; level: number };
type Need = { skill: string; min_level: number };
type Data = {
  is_manager: boolean;
  people: { user_id: string; name: string; skills: Skill[] }[];
  skills: string[];
  tasks: { id: string; title: string; project: string | null; needs: Need[] }[];
  demand: { id: string; skill: string; week_start: string; hours: number; note: string | null }[];
};

const LEVELS = ['', 'Learning', 'Can do with help', 'Can do alone', 'Very good', 'Expert'];

// Who can do what, what each task needs, and work expected but not yet in tasks.
function SkillsApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<'people' | 'tasks' | 'demand'>('people');
  const { busy, run } = useSubmit();

  const load = useCallback(() => {
    rpc<Data>('projects', 'rp_skills_overview').then((d) => { setData(d); setError(''); }).catch((err) => setError(err.message));
  }, []);
  useEffect(() => { load(); }, [load]);

  const save = (name: string, params: Record<string, unknown>, done: string) => run(async () => {
    try {
      await rpc('projects', name, params);
      toast.success(done);
      load();
    } catch (err: any) {
      toast.error('Could not save', { detail: err.message });
    }
  });

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Skills</h1>
          <p className="muted">Record what each person can do and what each task needs. Matching, the forecast and skills gaps all use this.</p>
        </div>
        <Segmented label="Show" value={tab} onChange={setTab}
          options={[{ value: 'people', label: 'People' }, { value: 'tasks', label: 'Task needs' }, { value: 'demand', label: 'Expected work' }]} />
      </div>
      <ErrorNotice message={error} onRetry={load} />
      {data && !data.is_manager && <p className="muted small">Only managers can change skills. You can look.</p>}
      <datalist id="rp-skills">{(data?.skills || []).map((s) => <option key={s} value={s} />)}</datalist>

      {!data ? (error ? null : <SkeletonTable rows={5} columns={3} />) : tab === 'people' ? (
        data.people.length === 0 ? <div className="card"><EmptyState icon="inbox" title="No people yet" /></div> : (
          <div className="card table-wrap">
            <table>
              <thead><tr><th scope="col">Person</th><th scope="col">Skills (level 1 to 5)</th>{data.is_manager && <th scope="col">Add or change</th>}</tr></thead>
              <tbody>
                {data.people.map((p) => (
                  <tr key={p.user_id}>
                    <td className="wrap"><strong>{p.name}</strong></td>
                    <td className="wrap">
                      {p.skills.length === 0 ? <span className="muted">None recorded</span> : p.skills.map((s) => (
                        <span key={s.skill} className="tag" title={LEVELS[s.level]} style={{ marginRight: 6 }}>
                          {s.skill} {s.level}
                          {data.is_manager && <button type="button" className="link small" disabled={busy} aria-label={`Remove ${s.skill} from ${p.name}`}
                            onClick={() => save('rp_set_person_skill', { p_user: p.user_id, p_skill: s.skill, p_level: null }, 'Skill removed')}> ×</button>}
                        </span>
                      ))}
                    </td>
                    {data.is_manager && <td><SkillForm busy={busy} label={`Skill for ${p.name}`}
                      onSave={(skill, level) => save('rp_set_person_skill', { p_user: p.user_id, p_skill: skill, p_level: level }, 'Skill saved')} /></td>}
                  </tr>
                ))}
              </tbody>
            </table>
            <p className="muted small">Levels: {LEVELS.slice(1).map((l, i) => `${i + 1} ${l.toLowerCase()}`).join(', ')}.</p>
          </div>
        )
      ) : tab === 'tasks' ? (
        data.tasks.length === 0 ? <div className="card"><EmptyState icon="inbox" title="No open tasks" /></div> : (
          <div className="card table-wrap">
            <table>
              <thead><tr><th scope="col">Task</th><th scope="col">Needs (lowest level)</th>{data.is_manager && <th scope="col">Add a need</th>}</tr></thead>
              <tbody>
                {data.tasks.map((t) => (
                  <tr key={t.id}>
                    <td className="wrap"><strong>{t.title}</strong>{t.project && <div className="muted small">{t.project}</div>}</td>
                    <td className="wrap">
                      {t.needs.length === 0 ? <span className="muted">Anyone can do it</span> : t.needs.map((n) => (
                        <span key={n.skill} className="tag" style={{ marginRight: 6 }}>
                          {n.skill} {n.min_level}+
                          {data.is_manager && <button type="button" className="link small" disabled={busy} aria-label={`Remove ${n.skill} need`}
                            onClick={() => save('rp_set_task_skill', { p_task: t.id, p_skill: n.skill, p_min_level: null }, 'Need removed')}> ×</button>}
                        </span>
                      ))}
                    </td>
                    {data.is_manager && <td><SkillForm busy={busy} label={`Need for ${t.title}`}
                      onSave={(skill, level) => save('rp_set_task_skill', { p_task: t.id, p_skill: skill, p_min_level: level }, 'Need saved')} /></td>}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )
      ) : (
        <div className="card table-wrap">
          <p className="muted">Work you expect but have not made tasks for yet, such as a contract you are likely to win. The forecast adds it to demand.</p>
          {data.is_manager && <DemandForm busy={busy} onSave={(p) => save('rp_set_demand', p, 'Expected work added')} />}
          {data.demand.length === 0 ? <EmptyState compact icon="inbox" title="No expected work" /> : (
            <table>
              <thead><tr><th scope="col">Week of</th><th scope="col">Skill</th><th scope="col" className="num">Hours</th><th scope="col">Note</th>{data.is_manager && <th />}</tr></thead>
              <tbody>
                {data.demand.map((d) => (
                  <tr key={d.id}>
                    <td>{formatDate(d.week_start)}</td><td>{d.skill}</td><td className="num">{d.hours}</td>
                    <td className="wrap muted">{d.note || ''}</td>
                    {data.is_manager && <td><button type="button" className="small ghost" disabled={busy}
                      onClick={() => save('rp_set_demand', { p_id: d.id, p_skill: null, p_week: null, p_hours: null, p_note: null, p_remove: true }, 'Removed')}>Remove</button></td>}
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </div>
      )}
    </div>
  );
}

function SkillForm({ busy, label, onSave }: { busy: boolean; label: string; onSave: (skill: string, level: number) => void }) {
  const [skill, setSkill] = useState('');
  const [level, setLevel] = useState('3');
  const submit = (e: FormEvent) => {
    e.preventDefault();
    if (!skill.trim()) return;
    onSave(skill.trim(), Number(level));
    setSkill('');
  };
  return (
    <form onSubmit={submit} className="row-actions">
      <input list="rp-skills" aria-label={label} placeholder="Skill" maxLength={60} value={skill} onChange={(e) => setSkill(e.target.value)} />
      <select aria-label="Level" value={level} onChange={(e) => setLevel(e.target.value)}>
        {[1, 2, 3, 4, 5].map((n) => <option key={n} value={n}>{n} {LEVELS[n].toLowerCase()}</option>)}
      </select>
      <button className="small" disabled={busy || !skill.trim()}>Save</button>
    </form>
  );
}

function DemandForm({ busy, onSave }: { busy: boolean; onSave: (p: Record<string, unknown>) => void }) {
  const [skill, setSkill] = useState('');
  const [week, setWeek] = useState('');
  const [hours, setHours] = useState('');
  const [note, setNote] = useState('');
  const submit = (e: FormEvent) => {
    e.preventDefault();
    onSave({ p_id: null, p_skill: skill.trim(), p_week: week, p_hours: Number(hours), p_note: note || null, p_remove: false });
    setSkill(''); setHours(''); setNote('');
  };
  return (
    <form onSubmit={submit} className="row-actions" style={{ marginBottom: 12, flexWrap: 'wrap' }}>
      <input list="rp-skills" aria-label="Skill" placeholder="Skill" maxLength={60} required value={skill} onChange={(e) => setSkill(e.target.value)} />
      <input type="date" aria-label="Week starting" required value={week} onChange={(e) => setWeek(e.target.value)} />
      <input type="number" aria-label="Hours" placeholder="Hours" min={1} max={10000} required value={hours} onChange={(e) => setHours(e.target.value)} />
      <input aria-label="Note" placeholder="Note (optional)" maxLength={300} value={note} onChange={(e) => setNote(e.target.value)} />
      <button className="primary small" disabled={busy}>Add</button>
    </form>
  );
}
