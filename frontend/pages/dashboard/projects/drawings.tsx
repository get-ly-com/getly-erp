import { useRouter } from 'next/router';
import { FormEvent, Fragment, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { FileLinks, FilePicker, removeProjectFiles, TransmittalModal, TRANSMITTAL_METHODS, TRANSMITTAL_PURPOSES, useFileUrls } from '@/components/ProjectFiles';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import ps from '@/styles/projects.module.css';
import { formatDate, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Drawings() {
  return <AppShell><DrawingsApp /></AppShell>;
}

const DISCIPLINES: Record<string, string> = {
  architectural: 'Architectural', structural: 'Structural', civil: 'Civil', mechanical: 'Mechanical', electrical: 'Electrical',
  plumbing: 'Plumbing', fire: 'Fire', landscape: 'Landscape', interiors: 'Interiors', other: 'Other'
};
const PURPOSES: Record<string, string> = {
  preliminary: 'Preliminary', for_information: 'For information', for_approval: 'For approval', for_tender: 'For tender',
  for_construction: 'For construction', as_built: 'As built'
};
type Tab = 'register' | 'transmittals';

function DrawingsApp() {
  const router = useRouter();
  const [projects, setProjects] = useState<any[] | null>(null);
  const [projectId, setProjectId] = useState('');
  const [people, setPeople] = useState<any[]>([]);
  const [data, setData] = useState<any>(null);
  const [transmittals, setTransmittals] = useState<any[] | null>(null);
  const [tab, setTab] = useState<Tab>('register');
  const [error, setError] = useState('');

  useEffect(() => {
    if (!router.isReady) return;
    rpc('projects', 'construction_projects').then((list: any[]) => {
      setProjects(list);
      const wanted = typeof router.query.project === 'string' ? router.query.project : '';
      setProjectId(list.find((p) => p.id === wanted)?.id || '');
      if (router.query.tab === 'transmittals') setTab('transmittals');
    }).catch((err) => setError(err.message));
    rpc('projects', 'people_list').then((list: any[]) => setPeople(list || [])).catch(() => setPeople([]));
  }, [router.isReady]);

  const pickProject = (id: string) => {
    setProjectId(id);
    router.replace({ pathname: router.pathname, query: id ? { project: id } : {} }, undefined, { shallow: true });
  };
  const load = async (id = projectId) => {
    try {
      const [d, t] = await Promise.all([
        rpc('projects', 'drawings_list', { p_project: id || null }),
        rpc('projects', 'transmittals_list', { p_project: id || null })
      ]);
      setData(d);
      setTransmittals(t || []);
      setError('');
    } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { if (projects) { setData(null); load(projectId); } }, [projectId, projects]);

  const drawings: any[] = data?.drawings || [];
  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Drawings</h1>
          <p className="muted">The drawing register: every revision on record, the current one flagged, and transmittals showing who got what.</p>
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
            <div className="card"><span className="muted">Drawings</span><strong>{drawings.length}</strong></div>
            <div className="card"><span className="muted">For construction</span><strong>{drawings.filter((d) => d.current?.purpose === 'for_construction').length}</strong></div>
            <div className="card"><span className="muted">Current revision not issued</span><strong>{drawings.filter((d) => d.current && !d.revisions.find((r: any) => r.id === d.current.id)?.issued?.length).length}</strong></div>
            <div className="card"><span className="muted">Transmittals</span><strong>{transmittals?.length || 0}</strong></div>
          </div>
          <Segmented label="Section" value={tab} onChange={setTab}
            options={[{ value: 'register', label: `Register ${drawings.length}` }, { value: 'transmittals', label: `Transmittals ${transmittals?.length || 0}` }]} />
          {tab === 'register'
            ? <RegisterTab rows={drawings} projectId={projectId} projects={projects || []} people={people} canEdit={data.can_edit} reload={load} />
            : <TransmittalsTab rows={transmittals || []} showProject={!projectId} reload={load} />}
        </>
      )}
    </div>
  );
}

function RegisterTab({ rows, projectId, projects, people, canEdit, reload }: {
  rows: any[]; projectId: string; projects: any[]; people: any[]; canEdit: boolean; reload: () => Promise<void>;
}) {
  const [search, setSearch] = useState('');
  const [discipline, setDiscipline] = useState('');
  const [open, setOpen] = useState<Record<string, boolean>>({});
  const [picked, setPicked] = useState<string[]>([]);
  const [editing, setEditing] = useState<any>(null);
  const [revising, setRevising] = useState<any>(null);
  const [issuing, setIssuing] = useState(false);
  const { busy, run } = useSubmit();
  const filtered = useMemo(() => {
    const q = search.trim().toLowerCase();
    return rows.filter((d) => (!discipline || d.discipline === discipline) && (!q || `${d.number} ${d.title}`.toLowerCase().includes(q)));
  }, [rows, search, discipline]);
  const paths = useMemo(() => rows.flatMap((d) => d.revisions.map((r: any) => r.file_path).filter(Boolean)), [rows]);
  const urls = useFileUrls(paths);
  useEffect(() => { setPicked((list) => list.filter((id) => rows.some((d) => d.id === id && d.current))); }, [rows]);

  const pickedRows = rows.filter((d) => picked.includes(d.id));
  const pickedProjects = Array.from(new Set(pickedRows.map((d) => d.project_id)));
  const toggle = (id: string) => setPicked(picked.includes(id) ? picked.filter((x) => x !== id) : [...picked, id]);
  const issue = () => {
    if (pickedProjects.length !== 1) { toast.error('Pick drawings from one project for each transmittal'); return; }
    setIssuing(true);
  };
  const removeRevision = async (d: any, r: any) => {
    if (!(await confirmDialog(`Remove revision ${r.revision} of ${d.number}? The previous revision becomes current again.`))) return;
    run(async () => {
      try {
        const res: any = await rpc('projects', 'delete_drawing_revision', { p_id: r.id });
        if (res.file_path) await removeProjectFiles([res.file_path]);
        toast.success('Revision removed');
        await reload();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  const removeDrawing = async (d: any) => {
    if (!(await confirmDialog(`Delete ${d.number} from the register?`))) return;
    run(async () => {
      try {
        const res: any = await rpc('projects', 'delete_drawing', { p_id: d.id });
        await removeProjectFiles(res.files || []);
        toast.success('Drawing deleted');
        await reload();
      } catch (err: any) { toast.error(err.message); }
    });
  };

  return (
    <div className="stack">
      <div className={ps.toolbar}>
        <input type="search" placeholder="Search number or title" value={search} onChange={(e) => setSearch(e.target.value)} aria-label="Search drawings" />
        <select value={discipline} onChange={(e) => setDiscipline(e.target.value)} aria-label="Discipline">
          <option value="">All disciplines</option>
          {Object.entries(DISCIPLINES).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
        </select>
        <div style={{ marginLeft: 'auto', display: 'flex', gap: 8, flexWrap: 'wrap' }}>
          {canEdit && picked.length > 0 && <button type="button" onClick={issue}>Issue {picked.length} by transmittal</button>}
          {canEdit && <button type="button" className="primary" onClick={() => setEditing({ project_id: projectId, discipline: 'architectural' })}>Add drawing</button>}
        </div>
      </div>
      {filtered.length === 0 ? (
        <div className="card"><EmptyState icon="projects" title={rows.length ? 'Nothing matches' : 'No drawings yet'}
          line={rows.length ? 'Try another discipline or search.' : 'Add each drawing with its revision so the site always builds from the current one.'} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr>{canEdit && <th aria-label="Pick" />}<th>Drawing</th>{!projectId && <th>Project</th>}<th>Discipline</th><th>Current rev</th><th>Issued for</th><th>File</th><th /></tr></thead>
            <tbody>
              {filtered.map((d) => {
                const cur = d.revisions.find((r: any) => r.id === d.current?.id);
                return (
                  <Fragment key={d.id}>
                    <tr>
                      {canEdit && <td><input type="checkbox" aria-label={`Pick ${d.number}`} disabled={!d.current} checked={picked.includes(d.id)} onChange={() => toggle(d.id)} /></td>}
                      <td><b>{d.number}</b><div className="small">{d.title}</div></td>
                      {!projectId && <td className="small">{d.project_number}<div className="muted">{d.project_name}</div></td>}
                      <td>{DISCIPLINES[d.discipline]}</td>
                      <td style={{ whiteSpace: 'nowrap' }}>{d.current ? <><span className="badge good">{d.current.revision}</span> <span className="muted small">{formatDate(d.current.revision_date)}</span></> : <span className="muted">None</span>}
                        {cur && !cur.issued.length && <div className="muted small">Not issued yet</div>}</td>
                      <td>{d.current ? PURPOSES[d.current.purpose] : '—'}</td>
                      <td>{d.current?.file_path ? <FileLinks paths={[d.current.file_path]} urls={urls} /> : <span className="muted">—</span>}</td>
                      <td style={{ whiteSpace: 'nowrap' }}>
                        <button type="button" onClick={() => setOpen({ ...open, [d.id]: !open[d.id] })} aria-expanded={Boolean(open[d.id])}>History {d.revisions.length}</button>
                        {canEdit && <button type="button" className="primary" onClick={() => setRevising(d)}>New revision</button>}
                        {canEdit && <button type="button" onClick={() => setEditing(d)}>Edit</button>}
                      </td>
                    </tr>
                    {open[d.id] && (
                      <tr>
                        <td colSpan={canEdit ? (projectId ? 7 : 8) : (projectId ? 6 : 7)} style={{ background: 'var(--sunken)' }}>
                          <table>
                            <thead><tr><th>Rev</th><th>Date</th><th>Issued for</th><th>Description</th><th>File</th><th>Transmittals</th><th /></tr></thead>
                            <tbody>
                              {d.revisions.map((r: any) => (
                                <tr key={r.id} style={r.status === 'superseded' ? { opacity: 0.7 } : undefined}>
                                  <td style={{ whiteSpace: 'nowrap' }}><b>{r.revision}</b> <span className={`badge ${r.status === 'current' ? 'good' : ''}`}>{r.status === 'current' ? 'Current' : 'Superseded'}</span>
                                    {r.superseded_at && <div className="muted small">Superseded {formatDate(r.superseded_at)}</div>}</td>
                                  <td>{formatDate(r.revision_date)}</td>
                                  <td>{PURPOSES[r.purpose]}</td>
                                  <td className="small">{r.description || '—'}{r.by_name && <div className="muted">Added by {r.by_name}</div>}</td>
                                  <td>{r.file_path ? <FileLinks paths={[r.file_path]} urls={urls} /> : '—'}</td>
                                  <td className="small">{r.issued.length ? r.issued.map((t: any) => `TR-${String(t.number).padStart(3, '0')} ${formatDate(t.sent_on)}`).join(', ') : <span className="muted">Not issued</span>}</td>
                                  <td>{canEdit && r.status === 'current' && !r.issued.length && <button type="button" disabled={busy} onClick={() => removeRevision(d, r)}>Remove</button>}</td>
                                </tr>
                              ))}
                            </tbody>
                          </table>
                          {canEdit && !d.revisions.some((r: any) => r.issued.length) && (
                            <button type="button" disabled={busy} onClick={() => removeDrawing(d)} style={{ marginTop: 8 }}>Delete drawing</button>
                          )}
                        </td>
                      </tr>
                    )}
                  </Fragment>
                );
              })}
            </tbody>
          </table>
        </div>
      )}
      {editing && <DrawingForm row={editing} projects={projects} onClose={() => setEditing(null)} onSaved={reload} />}
      {revising && <RevisionForm drawing={revising} onClose={() => setRevising(null)} onSaved={reload} />}
      {issuing && pickedProjects.length === 1 && (
        <TransmittalModal projectId={pickedProjects[0]} people={people} defaultPurpose="for_construction"
          items={{ drawing_revision_ids: pickedRows.map((d) => d.current.id), labels: pickedRows.map((d) => `${d.number} rev ${d.current.revision} ${d.title}`) }}
          onClose={() => setIssuing(false)} onSaved={async () => { setPicked([]); await reload(); }} />
      )}
    </div>
  );
}

function DrawingForm({ row, projects, onClose, onSaved }: { row: any; projects: any[]; onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState({ project: row.project_id || '', number: row.number || '', title: row.title || '', discipline: row.discipline || 'architectural',
    revision: '', revision_date: today(), purpose: 'for_information', description: '' });
  const [files, setFiles] = useState<string[]>([]);
  const { busy, run } = useSubmit();
  const set = (key: string) => (e: any) => setForm({ ...form, [key]: e.target.value });
  const save = (e: FormEvent) => {
    e.preventDefault();
    if (!form.project) { toast.error('Pick the project'); return; }
    run(async () => {
      try {
        await rpc('projects', 'save_drawing', {
          p_project: form.project, p_id: row.id || null,
          p_data: { number: form.number, title: form.title, discipline: form.discipline, ...(row.id ? {} : {
            revision: form.revision, revision_date: form.revision_date, purpose: form.purpose, description: form.description, file_path: files[0] || null }) }
        });
        toast.success('Drawing saved');
        await onSaved();
        onClose();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title={row.id ? `Edit ${row.number}` : 'Add drawing'} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        {!row.id && (
          <label>Project<select value={form.project} onChange={(e) => { setForm({ ...form, project: e.target.value }); setFiles([]); }} required>
            <option value="">Pick a project</option>
            {projects.map((p) => <option key={p.id} value={p.id}>{p.number} {p.name}</option>)}
          </select></label>
        )}
        <div className="form-grid">
          <label>Drawing number<input value={form.number} onChange={set('number')} required maxLength={60} placeholder="A-101" /></label>
          <label>Discipline<select value={form.discipline} onChange={set('discipline')}>
            {Object.entries(DISCIPLINES).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
          </select></label>
        </div>
        <label>Title<input value={form.title} onChange={set('title')} required maxLength={200} placeholder="Ground floor general arrangement" /></label>
        {!row.id && (
          <>
            <p className="muted small">First revision (optional, you can add it later)</p>
            <div className="form-grid">
              <label>Revision<input value={form.revision} onChange={set('revision')} maxLength={20} placeholder="P1" /></label>
              <label>Revision date<input type="date" value={form.revision_date} onChange={set('revision_date')} /></label>
              <label>Issued for<select value={form.purpose} onChange={set('purpose')}>
                {Object.entries(PURPOSES).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
              </select></label>
            </div>
            <label>What changed<input value={form.description} onChange={set('description')} maxLength={2000} placeholder="First issue" /></label>
            <FilePicker projectId={form.project} files={files} setFiles={setFiles} max={1} label="Drawing file" />
          </>
        )}
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}

function RevisionForm({ drawing, onClose, onSaved }: { drawing: any; onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState({ revision: '', revision_date: today(), purpose: drawing.current?.purpose || 'for_information', description: '' });
  const [files, setFiles] = useState<string[]>([]);
  const { busy, run } = useSubmit();
  const set = (key: string) => (e: any) => setForm({ ...form, [key]: e.target.value });
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('projects', 'add_drawing_revision', { p_drawing: drawing.id, p_data: { ...form, file_path: files[0] || null } });
        toast.success(drawing.current ? `Revision ${form.revision} is current; ${drawing.current.revision} is superseded` : `Revision ${form.revision} added`);
        await onSaved();
        onClose();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title={`New revision of ${drawing.number}`} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <p className="small">{drawing.title}{drawing.current && <span className="muted"> · current revision {drawing.current.revision}</span>}</p>
        <div className="form-grid">
          <label>Revision<input value={form.revision} onChange={set('revision')} required maxLength={20} placeholder="C02" /></label>
          <label>Revision date<input type="date" value={form.revision_date} onChange={set('revision_date')} required /></label>
          <label>Issued for<select value={form.purpose} onChange={set('purpose')}>
            {Object.entries(PURPOSES).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
          </select></label>
        </div>
        <label>What changed<textarea rows={2} value={form.description} onChange={set('description')} maxLength={2000} /></label>
        <FilePicker projectId={drawing.project_id} files={files} setFiles={setFiles} max={1} label="Drawing file" />
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>Add revision</button>
        </div>
      </form>
    </Modal>
  );
}

function TransmittalsTab({ rows, showProject, reload }: { rows: any[]; showProject: boolean; reload: () => Promise<void> }) {
  const { busy, run } = useSubmit();
  const remove = async (t: any) => {
    if (!(await confirmDialog(`Delete ${t.code}? Only do this if it was recorded by mistake.`))) return;
    run(async () => {
      try {
        await rpc('projects', 'delete_transmittal', { p_id: t.id });
        toast.success('Transmittal deleted');
        await reload();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  if (rows.length === 0) {
    return <div className="card"><EmptyState icon="projects" title="No transmittals yet" line="Pick drawings in the register and issue them, or send a submittal from its page." /></div>;
  }
  return (
    <div className="card table-wrap">
      <table>
        <thead><tr><th>No.</th>{showProject && <th>Project</th>}<th>Subject</th><th>Sent</th><th>To</th><th>Items</th><th /></tr></thead>
        <tbody>
          {rows.map((t) => (
            <tr key={t.id}>
              <td style={{ whiteSpace: 'nowrap' }}>{t.code}</td>
              {showProject && <td className="small">{t.project_number}<div className="muted">{t.project_name}</div></td>}
              <td><b>{t.subject}</b><div className="muted small">{TRANSMITTAL_PURPOSES[t.purpose]}</div>{t.note && <div className="small">{t.note}</div>}</td>
              <td style={{ whiteSpace: 'nowrap' }}>{formatDate(t.sent_on)}<div className="muted small">{TRANSMITTAL_METHODS[t.method]}{t.sent_by_name && `, ${t.sent_by_name}`}</div></td>
              <td className="small">{(t.recipients || []).map((r: any, i: number) => <div key={i}>{r.name}{r.company && <span className="muted">, {r.company}</span>}{r.email && <div className="muted">{r.email}</div>}</div>)}</td>
              <td className="small">
                <ul style={{ margin: 0, paddingLeft: 16 }}>
                  {t.items.map((i: any, at: number) => (
                    <li key={at}>{i.label}{i.copies > 1 && ` (${i.copies} copies)`}{i.revision_status === 'superseded' && <span className="badge warn" style={{ marginLeft: 4 }}>Superseded</span>}</li>
                  ))}
                </ul>
              </td>
              <td>{t.can_delete && <button type="button" disabled={busy} onClick={() => remove(t)}>Delete</button>}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}
