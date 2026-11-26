import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import ps from '@/styles/projects.module.css';
import { formatDate, today } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';

export default function SiteIssues() {
  return <AppShell><SiteIssuesApp /></AppShell>;
}

// Photos share the site diary bucket and its tenant/project folder rules.
const BUCKET = 'site-diary';
type Tab = 'rfi' | 'punch';

function SiteIssuesApp() {
  const router = useRouter();
  const [projects, setProjects] = useState<any[] | null>(null);
  const [projectId, setProjectId] = useState('');
  const [people, setPeople] = useState<any[]>([]);
  const [data, setData] = useState<any>(null);
  const [tab, setTab] = useState<Tab>('rfi');
  const [error, setError] = useState('');

  const loadProjects = () => {
    rpc('projects', 'construction_projects').then((list: any[]) => {
      setProjects(list);
      const wanted = typeof router.query.project === 'string' ? router.query.project : '';
      setProjectId(list.find((p) => p.id === wanted)?.id || list[0]?.id || '');
    }).catch((err) => setError(err.message));
    rpc('projects', 'people_list').then((list: any[]) => setPeople(list || [])).catch(() => setPeople([]));
  };
  useEffect(loadProjects, [router.query.project]);
  const pickProject = (id: string) => {
    setProjectId(id);
    router.replace({ pathname: router.pathname, query: { project: id } }, undefined, { shallow: true });
  };
  const load = async (id = projectId) => {
    if (!id) return;
    try {
      setData(await rpc('projects', 'site_issues', { p_project: id }));
      setError('');
    } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { setData(null); load(projectId); }, [projectId]);

  const rfis: any[] = data?.rfis || [];
  const punch: any[] = data?.punch || [];
  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>RFIs and snags</h1>
          <p className="muted">Questions to the design team and the punch list for handover, each with an owner, a due date and photos.</p>
        </div>
        {projects && projects.length > 0 && (
          <select value={projectId} onChange={(e) => pickProject(e.target.value)} aria-label="Project" style={{ minWidth: 0, maxWidth: '100%' }}>
            {projects.map((p) => <option key={p.id} value={p.id}>{p.number} {p.name}</option>)}
          </select>
        )}
      </div>
      <ErrorNotice message={error} onRetry={() => (projects ? load() : loadProjects())} />
      {projects && projects.length === 0 ? (
        <div className="card"><EmptyState icon="projects" title="No projects yet" line="Create a project first." action={{ label: 'New project', href: '/dashboard/projects?new=1' }} /></div>
      ) : !data ? (error ? null : <SkeletonTable rows={4} columns={6} />) : (
        <>
          <div className="stats">
            <div className="card"><span className="muted">Open RFIs</span><strong>{rfis.filter((r) => r.status === 'open').length}</strong></div>
            <div className="card"><span className="muted">RFIs overdue</span><strong>{rfis.filter((r) => r.overdue).length}</strong></div>
            <div className="card"><span className="muted">Open snags</span><strong>{punch.filter((p) => p.status !== 'closed').length}</strong></div>
            <div className="card"><span className="muted">Snags closed out</span><strong>{punch.filter((p) => p.status === 'closed').length} of {punch.length}</strong></div>
          </div>
          <Segmented label="Section" value={tab} onChange={setTab}
            options={[{ value: 'rfi', label: `RFIs ${rfis.length}` }, { value: 'punch', label: `Punch list ${punch.length}` }]} />
          {tab === 'rfi'
            ? <RfiTab projectId={projectId} rows={rfis} people={people} canEdit={data.can_edit} reload={load} />
            : <PunchTab projectId={projectId} rows={punch} people={people} canEdit={data.can_edit} reload={load} />}
        </>
      )}
    </div>
  );
}

function usePhotoUrls(rows: any[]) {
  const [urls, setUrls] = useState<Record<string, string>>({});
  useEffect(() => {
    const paths = rows.flatMap((r) => r.photos || []);
    if (!paths.length) return;
    getSupabase().storage.from(BUCKET).createSignedUrls(paths, 3600).then(({ data: signed }) => {
      const out: Record<string, string> = {};
      for (const row of signed || []) if (row.path && row.signedUrl) out[row.path] = row.signedUrl;
      setUrls(out);
    });
  }, [rows]);
  return urls;
}

function Photos({ paths, urls, alt }: { paths: string[]; urls: Record<string, string>; alt: string }) {
  if (!paths?.length) return null;
  return (
    <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap', marginTop: 4 }}>
      {paths.map((path) => urls[path]
        ? <a key={path} href={urls[path]} target="_blank" rel="noreferrer"><img src={urls[path]} alt={alt} loading="lazy" style={{ width: 56, height: 56, objectFit: 'cover', borderRadius: 6 }} /></a>
        : <span key={path} className="badge">{path.split('/').pop()}</span>)}
    </div>
  );
}

function PhotoPicker({ projectId, photos, setPhotos }: { projectId: string; photos: string[]; setPhotos: (p: string[]) => void }) {
  const [uploading, setUploading] = useState(false);
  const add = async (files: FileList | null) => {
    if (!files?.length) return;
    setUploading(true);
    try {
      const tenant = await currentTenantId();
      const added: string[] = [];
      for (const file of Array.from(files).slice(0, 20 - photos.length)) {
        const ext = (file.name.split('.').pop() || 'jpg').toLowerCase().replace(/[^a-z0-9]/g, '') || 'jpg';
        const path = `${tenant}/${projectId}/${Date.now()}-${Math.random().toString(36).slice(2, 8)}.${ext}`;
        const { error } = await getSupabase().storage.from(BUCKET).upload(path, file, { contentType: file.type || undefined, upsert: false });
        if (error) throw new Error(error.message.includes('row-level') ? 'You can’t add photos to this project' : 'A photo didn’t upload. Use JPG, PNG or WebP under 5 MB.');
        added.push(path);
      }
      setPhotos([...photos, ...added]);
    } catch (err: any) { toast.error(err.message); } finally { setUploading(false); }
  };
  return (
    <>
      <label>Photos<input type="file" accept="image/jpeg,image/png,image/webp" multiple disabled={uploading || photos.length >= 20} onChange={(e) => add(e.target.files)} /></label>
      {uploading && <p className="muted small">Uploading photos</p>}
      {photos.length > 0 && (
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
          {photos.map((path) => <button type="button" key={path} className="badge" onClick={() => setPhotos(photos.filter((p) => p !== path))}>{path.split('/').pop()} ×</button>)}
        </div>
      )}
    </>
  );
}

const Assignee = ({ people, value, onChange }: { people: any[]; value: string; onChange: (e: any) => void }) => (
  <label>Assigned to<select value={value} onChange={onChange}>
    <option value="">Nobody yet</option>
    {people.map((p) => <option key={p.user_id} value={p.user_id}>{p.name || p.email}</option>)}
  </select></label>
);

// ---------- RFIs ----------

function RfiTab({ projectId, rows, people, canEdit, reload }: { projectId: string; rows: any[]; people: any[]; canEdit: boolean; reload: () => Promise<void> }) {
  const [editing, setEditing] = useState<any>(null);
  const [answering, setAnswering] = useState<any>(null);
  const urls = usePhotoUrls(rows);
  return (
    <div className="stack">
      {canEdit && <div className={ps.toolbar}><button type="button" className="primary" style={{ marginLeft: 'auto' }} onClick={() => setEditing({ photos: [] })}>New RFI</button></div>}
      {rows.length === 0 ? (
        <div className="card"><EmptyState icon="projects" title="No RFIs" line="Log a question to the architect or engineer so the answer is on record." /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>No.</th><th>Subject</th><th>Assigned to</th><th>Due</th><th>Impact</th><th>Status</th><th /></tr></thead>
            <tbody>
              {rows.map((r) => (
                <tr key={r.id}>
                  <td>RFI-{String(r.number).padStart(3, '0')}</td>
                  <td><b>{r.subject}</b>{r.question && <div className="muted small">{r.question}</div>}
                    {r.answer && <div className="small"><b>Answer:</b> {r.answer}</div>}
                    <Photos paths={r.photos} urls={urls} alt={`RFI ${r.number} photo`} /></td>
                  <td>{r.assignee_name || <span className="muted">Unassigned</span>}</td>
                  <td>{r.due_date ? formatDate(r.due_date) : '—'}{r.overdue && <span className="badge bad" style={{ marginLeft: 4 }}>Overdue</span>}</td>
                  <td>{[r.cost_impact && 'Cost', r.schedule_impact && 'Programme'].filter(Boolean).join(', ') || '—'}</td>
                  <td><span className={`badge ${r.status === 'closed' ? 'good' : r.status === 'answered' ? 'warn' : ''}`}>{r.status}</span></td>
                  <td style={{ whiteSpace: 'nowrap' }}>
                    {canEdit && r.status !== 'closed' && <button type="button" onClick={() => setEditing(r)}>Edit</button>}
                    {canEdit && r.status !== 'closed' && <button type="button" className="primary" onClick={() => setAnswering(r)}>{r.status === 'open' ? 'Answer' : 'Close'}</button>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {editing && <RfiForm projectId={projectId} row={editing} people={people} onClose={() => setEditing(null)} onSaved={reload} />}
      {answering && <AnswerForm row={answering} onClose={() => setAnswering(null)} onSaved={reload} />}
    </div>
  );
}

function RfiForm({ projectId, row, people, onClose, onSaved }: { projectId: string; row: any; people: any[]; onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState({ subject: row.subject || '', question: row.question || '', assignee: row.assignee_id || '', due: row.due_date || '', cost: Boolean(row.cost_impact), schedule: Boolean(row.schedule_impact) });
  const [photos, setPhotos] = useState<string[]>(row.photos || []);
  const { busy, run } = useSubmit();
  const set = (key: string) => (e: any) => setForm({ ...form, [key]: e.target.type === 'checkbox' ? e.target.checked : e.target.value });
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('projects', 'save_rfi', {
          p_project: projectId, p_id: row.id || null, p_subject: form.subject, p_question: form.question, p_assignee: form.assignee || null,
          p_due: form.due || null, p_cost_impact: form.cost, p_schedule_impact: form.schedule, p_photos: photos
        });
        toast.success('RFI saved');
        await onSaved();
        onClose();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title={row.id ? `Edit RFI-${String(row.number).padStart(3, '0')}` : 'New RFI'} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <label>Subject<input value={form.subject} onChange={set('subject')} required maxLength={200} placeholder="Steel beam B4 bearing detail" /></label>
        <label>Question<textarea rows={4} value={form.question} onChange={set('question')} maxLength={5000} /></label>
        <div className="form-grid">
          <Assignee people={people} value={form.assignee} onChange={set('assignee')} />
          <label>Answer needed by<input type="date" value={form.due} min={today()} onChange={set('due')} /></label>
        </div>
        <div style={{ display: 'flex', gap: 16, flexWrap: 'wrap' }}>
          <label><input type="checkbox" checked={form.cost} onChange={set('cost')} /> May affect cost</label>
          <label><input type="checkbox" checked={form.schedule} onChange={set('schedule')} /> May affect programme</label>
        </div>
        <PhotoPicker projectId={projectId} photos={photos} setPhotos={setPhotos} />
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}

function AnswerForm({ row, onClose, onSaved }: { row: any; onClose: () => void; onSaved: () => Promise<void> }) {
  const [answer, setAnswer] = useState(row.answer || '');
  const { busy, run } = useSubmit();
  const send = (close: boolean) => run(async () => {
    try {
      await rpc('projects', 'answer_rfi', { p_id: row.id, p_answer: answer, p_close: close });
      toast.success(close ? 'RFI closed' : 'Answer recorded');
      await onSaved();
      onClose();
    } catch (err: any) { toast.error(err.message); }
  });
  return (
    <Modal title={`RFI-${String(row.number).padStart(3, '0')} answer`} onClose={onClose}>
      <div className="stack">
        <p><b>{row.subject}</b></p>
        <label>Answer<textarea rows={5} value={answer} onChange={(e) => setAnswer(e.target.value)} maxLength={5000} /></label>
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          {row.status === 'open' && <button type="button" disabled={busy || !answer.trim()} onClick={() => send(false)}>Save answer</button>}
          <button type="button" className="primary" disabled={busy} onClick={() => send(true)}>Answer and close</button>
        </div>
      </div>
    </Modal>
  );
}

// ---------- Punch list ----------

function PunchTab({ projectId, rows, people, canEdit, reload }: { projectId: string; rows: any[]; people: any[]; canEdit: boolean; reload: () => Promise<void> }) {
  const [editing, setEditing] = useState<any>(null);
  const urls = usePhotoUrls(rows);
  const { busy, run } = useSubmit();
  const move = (row: any, status: string) => run(async () => {
    try {
      await rpc('projects', 'set_punch_status', { p_id: row.id, p_status: status });
      toast.success(status === 'closed' ? 'Snag closed out' : status === 'ready' ? 'Marked ready to inspect' : 'Reopened');
      await reload();
    } catch (err: any) { toast.error(err.message); }
  });
  return (
    <div className="stack">
      {canEdit && <div className={ps.toolbar}><button type="button" className="primary" style={{ marginLeft: 'auto' }} onClick={() => setEditing({ priority: 'normal', photos: [] })}>Add snag</button></div>}
      {rows.length === 0 ? (
        <div className="card"><EmptyState icon="projects" title="Punch list is empty" line="Walk the job before handover and log each defect with a photo." /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>No.</th><th>Location</th><th>Defect</th><th>Trade</th><th>Assigned to</th><th>Due</th><th>Status</th><th /></tr></thead>
            <tbody>
              {rows.map((r) => (
                <tr key={r.id}>
                  <td>#{r.number}{r.priority === 'high' && <span className="badge bad" style={{ marginLeft: 4 }}>High</span>}</td>
                  <td>{r.location || '—'}</td>
                  <td>{r.description}<Photos paths={r.photos} urls={urls} alt={`Snag ${r.number} photo`} /></td>
                  <td>{r.trade || '—'}</td>
                  <td>{r.assignee_name || <span className="muted">Unassigned</span>}</td>
                  <td>{r.due_date ? formatDate(r.due_date) : '—'}{r.overdue && <span className="badge bad" style={{ marginLeft: 4 }}>Overdue</span>}</td>
                  <td><span className={`badge ${r.status === 'closed' ? 'good' : r.status === 'ready' ? 'warn' : ''}`}>{r.status === 'ready' ? 'Ready to inspect' : r.status}</span>
                    {r.closed_at && <div className="muted small">{formatDate(r.closed_at)}</div>}</td>
                  <td style={{ whiteSpace: 'nowrap' }}>
                    {canEdit && r.status !== 'closed' && <button type="button" onClick={() => setEditing(r)}>Edit</button>}
                    {canEdit && r.status === 'open' && <button type="button" disabled={busy} onClick={() => move(r, 'ready')}>Fixed</button>}
                    {canEdit && r.status === 'ready' && <button type="button" className="primary" disabled={busy} onClick={() => move(r, 'closed')}>Close out</button>}
                    {canEdit && r.status !== 'open' && <button type="button" disabled={busy} onClick={() => move(r, 'open')}>Reopen</button>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {editing && <PunchForm projectId={projectId} row={editing} people={people} onClose={() => setEditing(null)} onSaved={reload} />}
    </div>
  );
}

function PunchForm({ projectId, row, people, onClose, onSaved }: { projectId: string; row: any; people: any[]; onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState({ location: row.location || '', trade: row.trade || '', description: row.description || '', priority: row.priority || 'normal', assignee: row.assignee_id || '', due: row.due_date || '' });
  const [photos, setPhotos] = useState<string[]>(row.photos || []);
  const { busy, run } = useSubmit();
  const set = (key: string) => (e: any) => setForm({ ...form, [key]: e.target.value });
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('projects', 'save_punch_item', {
          p_project: projectId, p_id: row.id || null, p_location: form.location, p_trade: form.trade, p_description: form.description,
          p_priority: form.priority, p_assignee: form.assignee || null, p_due: form.due || null, p_photos: photos
        });
        toast.success('Snag saved');
        await onSaved();
        onClose();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title={row.id ? `Edit snag #${row.number}` : 'Add snag'} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <div className="form-grid">
          <label>Location<input value={form.location} onChange={set('location')} maxLength={200} placeholder="Plot 2, kitchen" /></label>
          <label>Trade<input value={form.trade} onChange={set('trade')} maxLength={100} placeholder="Decorator" /></label>
          <label>Priority<select value={form.priority} onChange={set('priority')}><option value="low">Low</option><option value="normal">Normal</option><option value="high">High</option></select></label>
          <Assignee people={people} value={form.assignee} onChange={set('assignee')} />
          <label>Fix by<input type="date" value={form.due} onChange={set('due')} /></label>
        </div>
        <label>Defect<textarea rows={3} value={form.description} onChange={set('description')} required maxLength={2000} /></label>
        <PhotoPicker projectId={projectId} photos={photos} setPhotos={setPhotos} />
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}
