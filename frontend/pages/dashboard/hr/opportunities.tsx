import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Internal opportunities: projects, open roles, cover and mentoring posted inside the company. Staff see how well
// their skills match and say they are interested; HR managers see who is interested and the best matches.
export default function Opportunities() {
  return <AppShell><OpportunitiesApp /></AppShell>;
}

type Match = { score: number | null; why: string };
type Interested = { employee_id: string; name: string; job_title: string | null; note: string | null; status: string; match: Match };
type Suggested = { employee_id: string; name: string; job_title: string | null; match: Match };
type Opp = {
  id: string; title: string; description: string | null; kind: string; department_id: string | null; department: string | null;
  skill_ids: string[]; skills: string[]; hours_per_week: number | null; starts_on: string | null; closes_on: string | null; status: string;
  my_match: Match | null; my_interest: { status: string; note: string | null } | null; interested: Interested[] | null; suggested: Suggested[] | null;
};
type Data = { is_manager: boolean; my_employee_id: string | null; opportunities: Opp[]; skills: { id: string; name: string }[]; departments: { id: string; name: string }[] };

const KIND: Record<string, string> = { project: 'Project', role: 'Open role', cover: 'Cover', mentoring: 'Mentoring' };
const STATUS: Record<string, string> = { open: 'Open', filled: 'Filled', closed: 'Closed' };
const blank = { title: '', description: '', kind: 'project', department_id: '', skill_ids: [] as string[], hours_per_week: '', starts_on: '', closes_on: '', status: 'open' };

function OpportunitiesApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState<any | null>(null);
  const [interest, setInterest] = useState<{ opp: Opp; note: string } | null>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try { setData(await rpc<Data>('hr', 'marketplace_overview')); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const act = (fn: () => Promise<any>, done: string) => run(async () => {
    try { await fn(); toast.success(done); await load(); return true; }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); return false; }
  });

  if (!data) return <div className="stack"><HrNav />{error ? <ErrorNotice title="Could not open opportunities" message={error} onRetry={load} /> : <><SkeletonStats count={3} /><SkeletonTable rows={4} columns={4} /></>}</div>;

  const open = data.opportunities.filter((o) => o.status === 'open');
  const save = async (e: FormEvent) => {
    e.preventDefault();
    if (await act(() => rpc('hr', 'opportunity_save', { p_data: form }), form.id ? 'Opportunity saved' : 'Opportunity posted')) setForm(null);
  };
  const sendInterest = async (e: FormEvent) => {
    e.preventDefault();
    if (!interest) return;
    if (await act(() => rpc('hr', 'opportunity_interest_set', { p_opportunity: interest.opp.id, p_note: interest.note }), 'Interest sent')) setInterest(null);
  };
  const toggleSkill = (id: string) => setForm({ ...form, skill_ids: form.skill_ids.includes(id) ? form.skill_ids.filter((x: string) => x !== id) : [...form.skill_ids, id] });

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <h1>Opportunities</h1>
          <p className="muted">Projects, open roles, cover and mentoring inside the company. Your match is worked out from the skills you hold.</p>
        </div>
        {data.is_manager && <button className="primary" onClick={() => setForm({ ...blank })}>Post an opportunity</button>}
      </div>

      <div className="stats">
        <div className="card"><div className="stat-label">Open now</div><div className="stat-value">{open.length}</div></div>
        <div className="card"><div className="stat-label">You are interested in</div><div className="stat-value">{data.opportunities.filter((o) => o.my_interest).length}</div></div>
        {data.is_manager && <div className="card"><div className="stat-label">People waiting for an answer</div><div className="stat-value">{data.opportunities.reduce((n, o) => n + (o.interested || []).filter((i) => i.status === 'interested').length, 0)}</div></div>}
      </div>

      {data.opportunities.length === 0 ? (
        <div className="card"><EmptyState icon="team" title="No opportunities yet" line={data.is_manager ? 'Post a project, an open role or a mentoring slot so people inside the company can put their hand up.' : 'Nothing is open right now. Check back later.'} /></div>
      ) : data.opportunities.map((o) => (
        <section key={o.id} className={`card stack ${o.status === 'open' ? '' : 'muted'}`} aria-label={o.title}>
          <div className="page-head">
            <div>
              <h2 style={{ margin: 0 }}>{o.title} <span className="badge">{KIND[o.kind]}</span> {o.status !== 'open' && <span className="badge closed">{STATUS[o.status]}</span>}</h2>
              <p className="muted small" style={{ margin: 0 }}>
                {o.department || 'Any team'}{o.hours_per_week ? ` · ${o.hours_per_week} hours a week` : ''}{o.starts_on ? ` · starts ${formatDate(o.starts_on)}` : ''}{o.closes_on ? ` · closes ${formatDate(o.closes_on)}` : ''}
              </p>
            </div>
            <div className="actions">
              {data.is_manager && <button className="ghost small" onClick={() => setForm({ ...o, department_id: o.department_id || '', hours_per_week: o.hours_per_week ?? '', starts_on: o.starts_on || '', closes_on: o.closes_on || '', description: o.description || '' })}>Edit</button>}
              {data.my_employee_id && o.status === 'open' && (o.my_interest
                ? (o.my_interest.status === 'interested'
                  ? <button className="ghost small" disabled={busy} onClick={() => act(() => rpc('hr', 'opportunity_interest_set', { p_opportunity: o.id, p_withdraw: true }), 'Interest withdrawn')}>Withdraw interest</button>
                  : <span className={`badge ${o.my_interest.status === 'accepted' ? 'done' : 'closed'}`}>{o.my_interest.status === 'accepted' ? 'You were picked' : 'Not this time'}</span>)
                : <button className="small" onClick={() => setInterest({ opp: o, note: '' })}>I’m interested</button>)}
            </div>
          </div>
          {o.description && <p className="small" style={{ margin: 0 }}>{o.description}</p>}
          {o.skills.length > 0 && <div className="actions">{o.skills.map((s) => <span key={s} className="chip">{s}</span>)}</div>}
          {o.my_match && o.my_match.score !== null && <p className="small" style={{ margin: 0 }}><strong>Your match: {o.my_match.score}%</strong> <span className="muted">{o.my_match.why}</span></p>}

          {data.is_manager && (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Interested</th><th className="num">Match</th><th>Why</th><th>Note</th><th /></tr></thead>
                <tbody>
                  {(o.interested || []).length === 0 && <tr><td colSpan={5} className="muted small">Nobody yet.</td></tr>}
                  {(o.interested || []).map((i) => (
                    <tr key={i.employee_id}>
                      <td>{i.name}{i.job_title && <span className="muted small" style={{ display: 'block' }}>{i.job_title}</span>}</td>
                      <td className="num">{i.match.score === null ? '—' : `${i.match.score}%`}</td>
                      <td className="small">{i.match.why}</td><td className="small">{i.note || '—'}</td>
                      <td className="num">{i.status === 'interested' && o.status === 'open' ? (
                        <>
                          <button className="small" disabled={busy} onClick={() => act(() => rpc('hr', 'opportunity_decide', { p_opportunity: o.id, p_employee: i.employee_id, p_accept: true }), `${i.name} picked`)}>Pick</button>
                          <button className="ghost small" disabled={busy} onClick={() => act(() => rpc('hr', 'opportunity_decide', { p_opportunity: o.id, p_employee: i.employee_id, p_accept: false }), 'Declined')}>Decline</button>
                        </>
                      ) : <span className={`badge ${i.status === 'accepted' ? 'done' : ''}`}>{i.status === 'accepted' ? 'Picked' : i.status === 'declined' ? 'Declined' : 'Waiting'}</span>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
              {(o.suggested || []).length > 0 && (
                <p className="small" style={{ margin: '8px 0 0' }}><strong>Good matches who have not applied:</strong> {(o.suggested || []).map((s) => `${s.name} (${s.match.score}%)`).join(', ')}</p>
              )}
            </div>
          )}
        </section>
      ))}

      {interest && (
        <Modal title={`Interested in ${interest.opp.title}`} onClose={() => setInterest(null)}>
          <form className="stack" onSubmit={sendInterest}>
            <label>A short note (optional)<textarea rows={3} maxLength={500} value={interest.note} onChange={(e) => setInterest({ ...interest, note: e.target.value })} placeholder="Why you would like this and when you are free" /></label>
            <div className="actions"><button type="button" className="ghost" onClick={() => setInterest(null)}>Cancel</button><button className="primary" disabled={busy}>Send</button></div>
          </form>
        </Modal>
      )}

      {form && (
        <Modal title={form.id ? 'Edit opportunity' : 'Post an opportunity'} onClose={() => setForm(null)} wide>
          <form className="stack" onSubmit={save}>
            <label>Title<input required maxLength={120} value={form.title} onChange={(e) => setForm({ ...form, title: e.target.value })} placeholder="e.g. Help set up the new stock system" /></label>
            <label>Type<select value={form.kind} onChange={(e) => setForm({ ...form, kind: e.target.value })}>{Object.entries(KIND).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
            <label>Team<select value={form.department_id} onChange={(e) => setForm({ ...form, department_id: e.target.value })}><option value="">Any team</option>{data.departments.map((d) => <option key={d.id} value={d.id}>{d.name}</option>)}</select></label>
            <label>What it involves<textarea rows={3} maxLength={2000} value={form.description} onChange={(e) => setForm({ ...form, description: e.target.value })} /></label>
            <fieldset><legend>Skills it needs</legend>
              {data.skills.length === 0 ? <p className="muted small">Add skills on the Skills page first.</p> : (
                <div className="actions">{data.skills.map((s) => <label key={s.id} className="small"><input type="checkbox" checked={form.skill_ids.includes(s.id)} onChange={() => toggleSkill(s.id)} /> {s.name}</label>)}</div>
              )}
            </fieldset>
            <label>Hours a week<input type="number" min={0} max={60} step="0.5" value={form.hours_per_week} onChange={(e) => setForm({ ...form, hours_per_week: e.target.value })} /></label>
            <label>Starts<input type="date" value={form.starts_on} onChange={(e) => setForm({ ...form, starts_on: e.target.value })} /></label>
            <label>Closes for interest<input type="date" value={form.closes_on} onChange={(e) => setForm({ ...form, closes_on: e.target.value })} /></label>
            {form.id && <label>Status<select value={form.status} onChange={(e) => setForm({ ...form, status: e.target.value })}>{Object.entries(STATUS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>}
            <div className="actions"><button type="button" className="ghost" onClick={() => setForm(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}
