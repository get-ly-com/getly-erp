import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import ps from '@/styles/projects.module.css';
import { formatDate, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Project meetings and minutes (migration 920): attendees, agenda with minutes, actions that can become
// project tasks, open actions carried to the next meeting, issued minutes are locked.
export default function Meetings() {
  return <AppShell><MeetingsApp /></AppShell>;
}

const KINDS: Record<string, string> = {
  progress: 'Progress', site: 'Site', design: 'Design', client: 'Client', safety: 'Safety', kickoff: 'Kick-off', handover: 'Handover', other: 'Other'
};

function MeetingsApp() {
  const router = useRouter();
  const [projects, setProjects] = useState<any[] | null>(null);
  const [projectId, setProjectId] = useState('');
  const [people, setPeople] = useState<any[]>([]);
  const [data, setData] = useState<any>(null);
  const [tab, setTab] = useState<'meetings' | 'actions'>('meetings');
  const [search, setSearch] = useState('');
  const [editing, setEditing] = useState<any>(null);
  const [openId, setOpenId] = useState('');
  const [error, setError] = useState('');

  useEffect(() => {
    if (!router.isReady) return;
    rpc('projects', 'construction_projects').then((list: any[]) => {
      setProjects(list);
      const wanted = typeof router.query.project === 'string' ? router.query.project : '';
      setProjectId(list.find((p) => p.id === wanted)?.id || '');
      if (typeof router.query.meeting === 'string') setOpenId(router.query.meeting);
    }).catch((err) => setError(err.message));
    rpc('projects', 'people_list').then((list: any[]) => setPeople(list || [])).catch(() => setPeople([]));
  }, [router.isReady]);

  const pickProject = (id: string) => {
    setProjectId(id);
    router.replace({ pathname: router.pathname, query: id ? { project: id } : {} }, undefined, { shallow: true });
  };
  const load = async (id = projectId) => {
    try { setData(await rpc('projects', 'meetings_list', { p_project: id || null })); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { if (projects) { setData(null); load(projectId); } }, [projectId, projects]);

  const all: any[] = data?.meetings || [];
  const actions: any[] = data?.open_actions || [];
  const rows = useMemo(() => {
    const q = search.trim().toLowerCase();
    return all.filter((r) => !q || [r.code, r.title, r.location, r.chair_name, r.project_name].some((v) => (v || '').toLowerCase().includes(q)));
  }, [all, search]);
  const closeDrawer = () => {
    setOpenId('');
    if (router.query.meeting) router.replace({ pathname: router.pathname, query: projectId ? { project: projectId } : {} }, undefined, { shallow: true });
  };
  const openMeeting = all.find((m) => m.id === openId) || null;

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Meetings and minutes</h1>
          <p className="muted">Agenda, who came, what was decided and who does what by when. Open actions carry over to the next meeting.</p>
        </div>
        {projects && projects.length > 0 && (
          <select value={projectId} onChange={(e) => pickProject(e.target.value)} aria-label="Project" style={{ minWidth: 0, maxWidth: '100%' }}>
            <option value="">All projects</option>
            {projects.map((p) => <option key={p.id} value={p.id}>{p.number} {p.name}</option>)}
          </select>
        )}
      </div>
      <ErrorNotice message={error} onRetry={() => load()} />
      {projects && projects.length === 0 ? (
        <div className="card"><EmptyState icon="projects" title="No projects yet" line="Create a project first." action={{ label: 'New project', href: '/dashboard/projects?new=1' }} /></div>
      ) : !data ? (error ? null : <SkeletonTable rows={4} columns={6} />) : (
        <>
          <div className="stats">
            <div className="card"><span className="muted">Meetings</span><strong>{all.length}</strong></div>
            <div className="card"><span className="muted">Minutes to issue</span><strong>{all.filter((m) => m.status === 'draft').length}</strong></div>
            <div className="card"><span className="muted">Open actions</span><strong>{actions.length}</strong></div>
            <div className="card"><span className="muted">Actions overdue</span><strong>{actions.filter((a) => a.overdue).length}</strong></div>
          </div>
          <div className={ps.toolbar}>
            <div className={ps.segmented} role="group" aria-label="View">
              <button type="button" aria-pressed={tab === 'meetings'} onClick={() => setTab('meetings')}>Meetings</button>
              <button type="button" aria-pressed={tab === 'actions'} onClick={() => setTab('actions')}>Open actions ({actions.length})</button>
            </div>
            {tab === 'meetings' && <input type="search" placeholder="Search number, title, place or chair" value={search} onChange={(e) => setSearch(e.target.value)} aria-label="Search meetings" />}
            {data.can_edit && <button type="button" className="primary" style={{ marginLeft: 'auto' }}
              onClick={() => setEditing({ project_id: projectId, held_on: today(), kind: 'progress', attendees: [], agenda: [] })}>New meeting</button>}
          </div>

          {tab === 'actions' ? (
            actions.length === 0 ? <div className="card"><EmptyState icon="projects" title="No open actions" line="Actions agreed in meetings show here until they are done." /></div> : (
              <div className="card table-wrap">
                <table>
                  <thead><tr><th>Action</th><th>Owner</th><th>Due</th><th>From</th></tr></thead>
                  <tbody>
                    {actions.map((a) => (
                      <tr key={a.id} onClick={() => setOpenId(a.meeting_id)} style={{ cursor: 'pointer' }}>
                        <td>{a.text}{a.task_id && <div className="muted small">Tracked as a task</div>}</td>
                        <td>{a.owner_name || <span className="muted">Nobody yet</span>}</td>
                        <td style={{ whiteSpace: 'nowrap' }}>{a.due_date ? formatDate(a.due_date) : '—'}{a.overdue && <span className="badge bad" style={{ marginLeft: 4 }}>Overdue</span>}</td>
                        <td className="small">{a.project_number} {a.meeting_code}<div className="muted">{formatDate(a.meeting_held_on)}</div></td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )
          ) : rows.length === 0 ? (
            <div className="card"><EmptyState icon="projects" title={all.length ? 'Nothing matches' : 'No meetings yet'}
              line={all.length ? 'Try another search.' : 'Record your progress, site and design meetings here, then issue the minutes.'} /></div>
          ) : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>No.</th>{!projectId && <th>Project</th>}<th>Meeting</th><th>Date</th><th>Chair</th><th>Actions</th><th>Minutes</th></tr></thead>
                <tbody>
                  {rows.map((m) => (
                    <tr key={m.id} onClick={() => setOpenId(m.id)} style={{ cursor: 'pointer' }}>
                      <td style={{ whiteSpace: 'nowrap' }}><button type="button" className="link" onClick={() => setOpenId(m.id)}>{m.code}</button></td>
                      {!projectId && <td className="small">{m.project_number}<div className="muted">{m.project_name}</div></td>}
                      <td><b>{m.title}</b><div className="muted small">{[KINDS[m.kind], m.location].filter(Boolean).join(' · ')}</div></td>
                      <td style={{ whiteSpace: 'nowrap' }}>{formatDate(m.held_on)}{m.start_time && <div className="muted small">{m.start_time}</div>}</td>
                      <td>{m.chair_name || <span className="muted">—</span>}</td>
                      <td className="small">{m.actions_open} open of {m.actions_total}</td>
                      <td>{m.status === 'issued' ? <span className="badge good">Issued</span> : <span className="badge">Draft</span>}
                        {m.client_visible && <div className="muted small">On client view</div>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          <MeetingDrawer id={openId} summary={openMeeting} canEdit={data.can_edit} people={people} onClose={closeDrawer} reload={load}
            onEdit={(d) => setEditing(d)} onNext={(d) => setEditing({
              project_id: d.project_id, held_on: d.next_meeting_on || today(), kind: d.kind, location: d.location, chair_id: d.chair_id,
              title: d.title.replace(/\d+\s*$/, (n: string) => String(Number(n) + 1)), start_time: d.start_time,
              attendees: (d.attendees || []).map((a: any) => ({ user_id: a.user_id, name: a.user_id ? undefined : a.name, company: a.company, present: true })),
              agenda: (d.agenda || []).map((g: any) => ({ title: g.title, notes: '' }))
            })} />
          {editing && <MeetingForm row={editing} projects={projects || []} people={people}
            onClose={() => setEditing(null)} onSaved={async (id) => { await load(); setOpenId(id); }} />}
        </>
      )}
    </div>
  );
}

function MeetingDrawer({ id, summary, canEdit, people, onClose, reload, onEdit, onNext }: {
  id: string; summary: any; canEdit: boolean; people: any[]; onClose: () => void; reload: () => Promise<void>;
  onEdit: (d: any) => void; onNext: (d: any) => void;
}) {
  const [d, setD] = useState<any>(null);
  const [adding, setAdding] = useState<any>(null);
  const { busy, run } = useSubmit();
  const loadDetail = () => id && rpc('projects', 'meeting_detail', { p_id: id }).then(setD).catch((err) => toast.error(err.message));
  useEffect(() => { setD(null); if (id) loadDetail(); }, [id, summary?.updated_at]);
  if (!id) return null;
  const refresh = async () => { await loadDetail(); await reload(); };

  const status = (action: string, done: string) => run(async () => {
    try { await rpc('projects', 'meeting_set_status', { p_id: id, p_action: action }); toast.success(done); await refresh(); } catch (err: any) { toast.error(err.message); }
  });
  const remove = async () => {
    if (!(await confirmDialog(`Delete ${d.code}? Its actions go too. Tasks made from them stay.`))) return;
    run(async () => {
      try { await rpc('projects', 'meeting_delete', { p_id: id }); toast.success('Meeting deleted'); onClose(); await reload(); } catch (err: any) { toast.error(err.message); }
    });
  };
  const toggleClient = () => run(async () => {
    try {
      await rpc('projects', 'meeting_save', { p_project: d.project_id, p_id: id, p_data: { client_visible: !d.client_visible } });
      toast.success(d.client_visible ? 'Hidden from the client view' : 'Shown on the client view');
      await refresh();
    } catch (err: any) { toast.error(err.message); }
  });
  const actionDone = (a: any) => run(async () => {
    try { await rpc('projects', 'meeting_action_set_done', { p_id: a.id, p_done: !a.done }); await refresh(); } catch (err: any) { toast.error(err.message); }
  });
  const toTask = (a: any) => run(async () => {
    try { await rpc('projects', 'meeting_action_to_task', { p_id: a.id }); toast.success('Task made on the project board'); await refresh(); } catch (err: any) { toast.error(err.message); }
  });
  const deleteAction = async (a: any) => {
    if (!(await confirmDialog('Remove this action?'))) return;
    run(async () => {
      try { await rpc('projects', 'meeting_action_delete', { p_id: a.id }); await refresh(); } catch (err: any) { toast.error(err.message); }
    });
  };

  const ActionRow = ({ a, carried }: { a: any; carried?: boolean }) => (
    <li style={{ display: 'flex', gap: 8, alignItems: 'flex-start', padding: '6px 0', borderBottom: '1px solid var(--border)' }}>
      <input type="checkbox" checked={a.done} disabled={!canEdit || !!a.task_id || busy} onChange={() => actionDone(a)}
        aria-label={a.task_id ? 'Follows its task' : 'Done'} title={a.task_id ? 'Follows its task on the project board' : undefined} style={{ marginTop: 3 }} />
      <div style={{ flex: 1, minWidth: 0 }}>
        <div style={{ textDecoration: a.done ? 'line-through' : 'none' }}>{a.text}</div>
        <div className="muted small">
          {[a.owner_name || 'Nobody yet', a.due_date && `due ${formatDate(a.due_date)}`, carried && `from ${a.meeting_code}`].filter(Boolean).join(' · ')}
          {a.overdue && <span className="badge bad" style={{ marginLeft: 6 }}>Overdue</span>}
          {a.task_id && <> · <Link href={`/dashboard/projects/${a.project_id}`}>Task on the board</Link></>}
        </div>
      </div>
      {canEdit && !carried && (
        <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap', justifyContent: 'flex-end' }}>
          {!a.task_id && !a.done && <button type="button" className="link" disabled={busy} onClick={() => toTask(a)}>Make a task</button>}
          <button type="button" className="link" onClick={() => setAdding(a)}>Edit</button>
          <button type="button" className="link" disabled={busy} onClick={() => deleteAction(a)}>Remove</button>
        </div>
      )}
    </li>
  );

  return (
    <Drawer open title={d ? `${d.code} ${d.title}` : 'Meeting'} subtitle={d ? `${d.project_number} ${d.project_name} · ${formatDate(d.held_on)}${d.start_time ? ` ${d.start_time}` : ''}` : ''}
      onClose={onClose} width={640}
      footer={canEdit && d && (
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', justifyContent: 'flex-end' }}>
          {d.can_manage && <button type="button" disabled={busy} onClick={remove}>Delete</button>}
          {d.status === 'draft' && <button type="button" onClick={() => onEdit(d)}>Edit minutes</button>}
          {d.status === 'issued' && d.can_manage && <button type="button" disabled={busy} onClick={() => status('reopen', 'Minutes back in draft')}>Reopen</button>}
          {d.status === 'issued' && d.can_manage && <button type="button" disabled={busy} onClick={toggleClient}>{d.client_visible ? 'Hide from client' : 'Show to client'}</button>}
          <button type="button" onClick={() => onNext(d)}>Plan next meeting</button>
          {d.status === 'draft' && d.can_manage && <button type="button" className="primary" disabled={busy}
            onClick={async () => { if ((await confirmDialog('Issue these minutes? They are locked once issued and the people at the meeting get a notification.'))) status('issue', 'Minutes issued'); }}>Issue minutes</button>}
        </div>
      )}>
      {!d ? <p className="muted small">Loading</p> : (
        <div className="stack">
          <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
            {d.status === 'issued' ? <span className="badge good">Issued {formatDate(d.issued_at)}{d.issued_by_name && ` by ${d.issued_by_name}`}</span> : <span className="badge">Draft</span>}
            <span className="badge">{KINDS[d.kind]}</span>
            {d.client_visible && <span className="badge">On the client view</span>}
          </div>
          <dl className="small" style={{ display: 'grid', gridTemplateColumns: 'max-content 1fr', gap: '4px 12px', margin: 0 }}>
            <dt className="muted">Where</dt><dd>{d.location || '—'}</dd>
            <dt className="muted">Chair</dt><dd>{d.chair_name || '—'}</dd>
            {d.next_meeting_on && <><dt className="muted">Next meeting</dt><dd>{formatDate(d.next_meeting_on)}</dd></>}
          </dl>

          <h3 style={{ margin: '8px 0 0' }}>Attendees</h3>
          {(d.attendees || []).length === 0 ? <p className="muted small">Nobody recorded.</p> : (
            <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
              {d.attendees.map((a: any, i: number) => (
                <li key={i}>{a.name}{a.company && <span className="muted">, {a.company}</span>}{a.present === false && <span className="badge" style={{ marginLeft: 6 }}>Apologies</span>}</li>
              ))}
            </ul>
          )}

          {(d.carried || []).length > 0 && (
            <>
              <h3 style={{ margin: '8px 0 0' }}>Open actions from earlier meetings</h3>
              <ul style={{ listStyle: 'none', margin: 0, padding: 0 }} className="small">{d.carried.map((a: any) => <ActionRow key={a.id} a={a} carried />)}</ul>
            </>
          )}

          <h3 style={{ margin: '8px 0 0' }}>Agenda and minutes</h3>
          {(d.agenda || []).length === 0 ? <p className="muted small">No agenda items.</p> : (
            <ol style={{ margin: 0, paddingLeft: 20 }} className="stack">
              {d.agenda.map((g: any) => (
                <li key={g.id}><b>{g.title}</b>{g.notes ? <p className="small" style={{ whiteSpace: 'pre-wrap', margin: '4px 0 0' }}>{g.notes}</p> : <p className="muted small" style={{ margin: '4px 0 0' }}>No notes</p>}</li>
              ))}
            </ol>
          )}
          {d.notes && <><h3 style={{ margin: '8px 0 0' }}>Other notes</h3><p className="small" style={{ whiteSpace: 'pre-wrap', margin: 0 }}>{d.notes}</p></>}

          <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
            <h3 style={{ margin: '8px 0 0' }}>Actions</h3>
            {canEdit && <button type="button" onClick={() => setAdding({})}>Add action</button>}
          </div>
          {(d.actions || []).length === 0 ? <p className="muted small">No actions agreed.</p>
            : <ul style={{ listStyle: 'none', margin: 0, padding: 0 }} className="small">{d.actions.map((a: any) => <ActionRow key={a.id} a={a} />)}</ul>}
        </div>
      )}
      {adding && d && <ActionForm meetingId={d.id} row={adding} people={people} onClose={() => setAdding(null)} onSaved={refresh} />}
    </Drawer>
  );
}

function ActionForm({ meetingId, row, people, onClose, onSaved }: { meetingId: string; row: any; people: any[]; onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState({ text: row.text || '', owner: row.owner_id || (row.outside_owner ? 'outside' : ''), outside: row.outside_owner || '', due: row.due_date || '' });
  const { busy, run } = useSubmit();
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('projects', 'meeting_action_save', {
          p_meeting: meetingId, p_id: row.id || null,
          p_data: { text: form.text, owner_id: form.owner && form.owner !== 'outside' ? form.owner : null, owner_name: form.owner === 'outside' ? form.outside : null, due_date: form.due || null }
        });
        toast.success('Action saved');
        onClose();
        await onSaved();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title={row.id ? 'Edit action' : 'Add action'} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <label>Action<input value={form.text} onChange={(e) => setForm({ ...form, text: e.target.value })} required maxLength={500} placeholder="Send the revised programme to the client" /></label>
        <div className="form-grid">
          <label>Owner<select value={form.owner} onChange={(e) => setForm({ ...form, owner: e.target.value })}>
            <option value="">Nobody yet</option>
            {people.map((p) => <option key={p.user_id} value={p.user_id}>{p.name || p.email}</option>)}
            <option value="outside">Someone outside the team</option>
          </select></label>
          {form.owner === 'outside' && <label>Their name<input value={form.outside} onChange={(e) => setForm({ ...form, outside: e.target.value })} required maxLength={120} placeholder="Tom Ray, Acme Steel" /></label>}
          <label>Due<input type="date" value={form.due} onChange={(e) => setForm({ ...form, due: e.target.value })} /></label>
        </div>
        {row.task_id && <p className="muted small" style={{ margin: 0 }}>The linked task gets the same wording, owner and due date.</p>}
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}

function MeetingForm({ row, projects, people, onClose, onSaved }: { row: any; projects: any[]; people: any[]; onClose: () => void; onSaved: (id: string) => Promise<void> }) {
  const [form, setForm] = useState({
    project: row.project_id || '', title: row.title || '', kind: row.kind || 'progress', held_on: row.held_on || today(), start_time: row.start_time || '',
    location: row.location || '', chair: row.chair_id || '', notes: row.notes || '', next: row.next_meeting_on || ''
  });
  const [attendees, setAttendees] = useState<any[]>((row.attendees || []).map((a: any) => ({ ...a })));
  const [agenda, setAgenda] = useState<any[]>((row.agenda || []).map((g: any) => ({ ...g })));
  const [guest, setGuest] = useState({ name: '', company: '' });
  const { busy, run } = useSubmit();
  const set = (key: string) => (e: any) => setForm({ ...form, [key]: e.target.value });
  const team = attendees.filter((a) => a.user_id).map((a) => a.user_id);
  const toggleTeam = (id: string) => setAttendees(team.includes(id) ? attendees.filter((a) => a.user_id !== id) : [...attendees, { user_id: id, present: true }]);
  const patchAtt = (i: number, p: any) => setAttendees(attendees.map((a, n) => (n === i ? { ...a, ...p } : a)));
  const patchAgenda = (i: number, p: any) => setAgenda(agenda.map((g, n) => (n === i ? { ...g, ...p } : g)));
  const nameOf = (a: any) => a.user_id ? (people.find((p) => p.user_id === a.user_id)?.name || a.name || 'Team member') : a.name;

  const save = (e: FormEvent) => {
    e.preventDefault();
    if (!form.project) { toast.error('Pick the project'); return; }
    run(async () => {
      try {
        const id: string = await rpc('projects', 'meeting_save', {
          p_project: form.project, p_id: row.id || null,
          p_data: {
            title: form.title, kind: form.kind, held_on: form.held_on, start_time: form.start_time || null, location: form.location,
            chair_id: form.chair || null, notes: form.notes, next_meeting_on: form.next || null,
            attendees: attendees.map((a) => (a.user_id ? { user_id: a.user_id, company: a.company, present: a.present !== false } : { name: a.name, company: a.company, present: a.present !== false })),
            agenda: agenda.filter((g) => (g.title || '').trim()).map((g) => ({ id: g.id, title: g.title, notes: g.notes }))
          }
        });
        toast.success('Meeting saved');
        onClose();
        await onSaved(id);
      } catch (err: any) { toast.error(err.message); }
    });
  };

  return (
    <Modal title={row.id ? `Edit ${row.code}` : 'New meeting'} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        {!row.id && (
          <label>Project<select value={form.project} onChange={set('project')} required>
            <option value="">Pick a project</option>
            {projects.map((p) => <option key={p.id} value={p.id}>{p.number} {p.name}</option>)}
          </select></label>
        )}
        <label>Title<input value={form.title} onChange={set('title')} required maxLength={200} placeholder="Progress meeting 4" /></label>
        <div className="form-grid">
          <label>Type<select value={form.kind} onChange={set('kind')}>
            {Object.entries(KINDS).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
          </select></label>
          <label>Date<input type="date" value={form.held_on} onChange={set('held_on')} required /></label>
          <label>Start time<input type="time" value={form.start_time} onChange={set('start_time')} /></label>
          <label>Where<input value={form.location} onChange={set('location')} maxLength={200} placeholder="Site cabin or video call" /></label>
          <label>Chair<select value={form.chair} onChange={set('chair')}>
            <option value="">Not set</option>
            {people.map((p) => <option key={p.user_id} value={p.user_id}>{p.name || p.email}</option>)}
          </select></label>
          <label>Next meeting<input type="date" value={form.next} onChange={set('next')} /></label>
        </div>

        <fieldset style={{ border: 0, padding: 0, margin: 0 }} className="stack">
          <legend className="small"><b>Who came</b></legend>
          <div style={{ display: 'flex', gap: '6px 16px', flexWrap: 'wrap' }}>
            {people.map((p) => <label key={p.user_id} className="small"><input type="checkbox" checked={team.includes(p.user_id)} onChange={() => toggleTeam(p.user_id)} /> {p.name || p.email}</label>)}
          </div>
          {attendees.length > 0 && (
            <ul className="small" style={{ listStyle: 'none', margin: 0, padding: 0 }}>
              {attendees.map((a, i) => (
                <li key={a.user_id || `${a.name}-${i}`} style={{ display: 'flex', gap: 8, alignItems: 'center', flexWrap: 'wrap', padding: '4px 0' }}>
                  <span style={{ flex: '1 1 140px' }}>{nameOf(a)}</span>
                  <input value={a.company || ''} maxLength={120} placeholder="Company" aria-label="Company" style={{ flex: '1 1 120px' }} onChange={(e) => patchAtt(i, { company: e.target.value })} />
                  <label><input type="checkbox" checked={a.present !== false} onChange={(e) => patchAtt(i, { present: e.target.checked })} /> Present</label>
                  {!a.user_id && <button type="button" className="link" onClick={() => setAttendees(attendees.filter((_, n) => n !== i))}>Remove</button>}
                </li>
              ))}
            </ul>
          )}
          <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
            <input value={guest.name} maxLength={120} placeholder="Someone from outside" aria-label="Guest name" style={{ flex: '1 1 140px' }} onChange={(e) => setGuest({ ...guest, name: e.target.value })} />
            <input value={guest.company} maxLength={120} placeholder="Their company" aria-label="Guest company" style={{ flex: '1 1 120px' }} onChange={(e) => setGuest({ ...guest, company: e.target.value })} />
            <button type="button" disabled={!guest.name.trim()} onClick={() => { setAttendees([...attendees, { name: guest.name.trim(), company: guest.company.trim(), present: true }]); setGuest({ name: '', company: '' }); }}>Add</button>
          </div>
        </fieldset>

        <fieldset style={{ border: 0, padding: 0, margin: 0 }} className="stack">
          <legend className="small"><b>Agenda and minutes</b></legend>
          {agenda.map((g, i) => (
            <div key={g.id || i} style={{ display: 'grid', gap: 6, borderBottom: '1px solid var(--border)', paddingBottom: 8 }}>
              <div style={{ display: 'flex', gap: 8 }}>
                <input value={g.title || ''} maxLength={200} placeholder={`Item ${i + 1}`} aria-label="Agenda item" style={{ flex: 1 }} onChange={(e) => patchAgenda(i, { title: e.target.value })} />
                <button type="button" className="link" onClick={() => setAgenda(agenda.filter((_, n) => n !== i))}>Remove</button>
              </div>
              <textarea rows={2} value={g.notes || ''} maxLength={5000} placeholder="What was discussed and decided" aria-label="Minutes" onChange={(e) => patchAgenda(i, { notes: e.target.value })} />
            </div>
          ))}
          {agenda.length < 50 && <button type="button" onClick={() => setAgenda([...agenda, { title: '', notes: '' }])}>Add agenda item</button>}
        </fieldset>
        <label>Other notes<textarea rows={3} value={form.notes} onChange={set('notes')} maxLength={20000} /></label>
        <p className="muted small" style={{ margin: 0 }}>Add actions from the meeting page after saving.</p>
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}
