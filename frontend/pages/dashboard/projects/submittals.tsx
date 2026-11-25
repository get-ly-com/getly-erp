import { useRouter } from 'next/router';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { FileLinks, FilePicker, removeProjectFiles, TransmittalModal, TRANSMITTAL_PURPOSES, trCode, useFileUrls } from '@/components/ProjectFiles';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import ps from '@/styles/projects.module.css';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Submittals() {
  return <AppShell><SubmittalsApp /></AppShell>;
}

const KINDS: Record<string, string> = {
  shop_drawing: 'Shop drawing', product_data: 'Product data', sample: 'Sample', method_statement: 'Method statement'
};
const STATUS: Record<string, string> = {
  draft: 'Draft', submitted: 'Submitted', under_review: 'Under review', approved: 'Approved', approved_as_noted: 'Approved as noted',
  revise_resubmit: 'Revise and resubmit', rejected: 'Rejected'
};
const BALL: Record<string, string> = { submitter: 'Submitter', contractor: 'Our team', reviewer: 'Reviewer', approver: 'Approver', none: 'Closed' };
const tone = (s: string) => (s === 'approved' || s === 'approved_as_noted' ? 'good' : s === 'revise_resubmit' ? 'warn' : s === 'rejected' ? 'bad' : '');
const ACTION_WORD: Record<string, string> = {
  created: 'Created', edited: 'Edited', submit: 'Submitted', start_review: 'Review started', approved: 'Approved', approved_as_noted: 'Approved as noted',
  revise_resubmit: 'Returned to revise and resubmit', rejected: 'Rejected', new_revision: 'New revision opened', ball_in_court: 'Ball in court moved',
  transmittal: 'Sent on transmittal'
};

function SubmittalsApp() {
  const router = useRouter();
  const [projects, setProjects] = useState<any[] | null>(null);
  const [projectId, setProjectId] = useState('');
  const [people, setPeople] = useState<any[]>([]);
  const [data, setData] = useState<any>(null);
  const [status, setStatus] = useState('open');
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
      if (typeof router.query.submittal === 'string') { setOpenId(router.query.submittal); setStatus('all'); }
    }).catch((err) => setError(err.message));
    rpc('projects', 'people_list').then((list: any[]) => setPeople(list || [])).catch(() => setPeople([]));
  }, [router.isReady]);

  const pickProject = (id: string) => {
    setProjectId(id);
    router.replace({ pathname: router.pathname, query: id ? { project: id } : {} }, undefined, { shallow: true });
  };
  const load = async (id = projectId) => {
    try {
      setData(await rpc('projects', 'submittals_list', { p_project: id || null }));
      setError('');
    } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { if (projects) { setData(null); load(projectId); } }, [projectId, projects]);

  const all: any[] = data?.submittals || [];
  const rows = useMemo(() => {
    const q = search.trim().toLowerCase();
    return all.filter((r) => (status === 'all' ? true : status === 'open' ? ['draft', 'submitted', 'under_review', 'revise_resubmit'].includes(r.status)
      : status === 'overdue' ? r.overdue : r.status === status)
      && (!q || [r.code, r.title, r.spec_section, r.vendor_name, r.submitter_name].some((v) => (v || '').toLowerCase().includes(q))));
  }, [all, status, search]);
  const current = all.find((r) => r.id === openId) || null;
  const closeDrawer = () => {
    setOpenId('');
    if (router.query.submittal) router.replace({ pathname: router.pathname, query: projectId ? { project: projectId } : {} }, undefined, { shallow: true });
  };

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Submittals</h1>
          <p className="muted">Shop drawings, product data, samples and method statements from subcontractors and suppliers, with each revision and review on record.</p>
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
      ) : !data ? (error ? null : <SkeletonTable rows={4} columns={7} />) : (
        <>
          <div className="stats">
            <div className="card"><span className="muted">Waiting for review</span><strong>{all.filter((r) => ['submitted', 'under_review'].includes(r.status)).length}</strong></div>
            <div className="card"><span className="muted">Reviews overdue</span><strong>{all.filter((r) => r.overdue).length}</strong></div>
            <div className="card"><span className="muted">To revise and resubmit</span><strong>{all.filter((r) => r.status === 'revise_resubmit').length}</strong></div>
            <div className="card"><span className="muted">Approved</span><strong>{all.filter((r) => ['approved', 'approved_as_noted'].includes(r.status)).length} of {all.length}</strong></div>
          </div>
          <div className={ps.toolbar}>
            <input type="search" placeholder="Search number, title, spec or supplier" value={search} onChange={(e) => setSearch(e.target.value)} aria-label="Search submittals" />
            <select value={status} onChange={(e) => setStatus(e.target.value)} aria-label="Status">
              <option value="open">Open</option>
              <option value="overdue">Overdue reviews</option>
              <option value="all">All statuses</option>
              {Object.entries(STATUS).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
            </select>
            {data.can_edit && <button type="button" className="primary" style={{ marginLeft: 'auto' }} onClick={() => setEditing({ kind: 'shop_drawing', reviewer_ids: [], files: [], project_id: projectId })}>New submittal</button>}
          </div>
          {rows.length === 0 ? (
            <div className="card"><EmptyState icon="projects" title={all.length ? 'Nothing matches' : 'No submittals yet'}
              line={all.length ? 'Try another status or search.' : 'Log each shop drawing, product data sheet, sample or method statement so its review is tracked.'} /></div>
          ) : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>No.</th>{!projectId && <th>Project</th>}<th>Title</th><th>From</th><th>Reviewers</th><th>Due</th><th>Ball in court</th><th>Status</th></tr></thead>
                <tbody>
                  {rows.map((r) => (
                    <tr key={r.id} onClick={() => setOpenId(r.id)} style={{ cursor: 'pointer' }}>
                      <td style={{ whiteSpace: 'nowrap' }}><button type="button" className="link" onClick={() => setOpenId(r.id)}>{r.code}</button>
                        <div className="muted small">Rev {r.revision}</div></td>
                      {!projectId && <td className="small">{r.project_number}<div className="muted">{r.project_name}</div></td>}
                      <td><b>{r.title}</b><div className="muted small">{[r.spec_section, KINDS[r.kind]].filter(Boolean).join(' · ')}</div></td>
                      <td>{r.vendor_name || r.submitter_name || <span className="muted">Not set</span>}</td>
                      <td className="small">{[...(r.reviewer_names || []), r.approver_name && `${r.approver_name} (approver)`].filter(Boolean).join(', ') || <span className="muted">Nobody yet</span>}</td>
                      <td style={{ whiteSpace: 'nowrap' }}>{r.due_date ? formatDate(r.due_date) : '—'}{r.overdue && <span className="badge bad" style={{ marginLeft: 4 }}>Overdue</span>}</td>
                      <td>{BALL[r.ball_in_court] || r.ball_in_court}</td>
                      <td><span className={`badge ${tone(r.status)}`}>{STATUS[r.status]}</span></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          <SubmittalDrawer row={current} canEdit={data.can_edit} people={people} onClose={closeDrawer} onEdit={(r) => setEditing(r)} reload={load} />
          {editing && <SubmittalForm row={editing} projects={projects || []} people={people} vendors={data.vendors || []}
            onClose={() => setEditing(null)} onSaved={async (id) => { await load(); setOpenId(id); }} />}
        </>
      )}
    </div>
  );
}

function SubmittalDrawer({ row, canEdit, people, onClose, onEdit, reload }: {
  row: any; canEdit: boolean; people: any[]; onClose: () => void; onEdit: (r: any) => void; reload: () => Promise<void>;
}) {
  const [detail, setDetail] = useState<any>(null);
  const [reviewing, setReviewing] = useState(false);
  const [sending, setSending] = useState(false);
  const { busy, run } = useSubmit();
  const loadDetail = () => row && rpc('projects', 'submittal_detail', { p_id: row.id }).then(setDetail).catch((err) => toast.error(err.message));
  useEffect(() => { setDetail(null); if (row) loadDetail(); }, [row?.id, row?.updated_at]);
  const paths: string[] = useMemo(() => (detail?.revisions || []).flatMap((r: any) => r.files || []), [detail]);
  const urls = useFileUrls(paths);
  if (!row) return null;

  const act = (action: string, note?: string, done?: string) => run(async () => {
    try {
      await rpc('projects', 'submittal_action', { p_id: row.id, p_action: action, p_note: note ?? null });
      toast.success(done || 'Saved');
      await reload();
    } catch (err: any) { toast.error(err.message); }
  });
  const remove = async () => {
    if (!(await confirmDialog(`Delete ${row.code}? Its files are removed too.`))) return;
    run(async () => {
      try {
        const res: any = await rpc('projects', 'delete_submittal', { p_id: row.id });
        await removeProjectFiles(res.files || []);
        toast.success('Submittal deleted');
        onClose();
        await reload();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  const closed = ['approved', 'approved_as_noted', 'rejected'].includes(row.status);

  return (
    <Drawer open title={`${row.code} ${row.title}`} subtitle={`${row.project_number} ${row.project_name} · Rev ${row.revision}`} onClose={onClose} width={620}
      footer={canEdit && (
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', justifyContent: 'flex-end' }}>
          {((row.status === 'draft' && row.revision === 0) || (row.status === 'rejected' && row.can_decide)) && <button type="button" disabled={busy} onClick={remove}>Delete</button>}
          {!closed && <button type="button" onClick={() => onEdit(row)}>Edit</button>}
          <button type="button" onClick={() => setSending(true)}>Record transmittal</button>
          {row.status === 'draft' && <button type="button" className="primary" disabled={busy} onClick={() => act('submit', undefined, 'Submitted for review')}>Submit for review</button>}
          {row.status === 'submitted' && row.can_review && <button type="button" disabled={busy} onClick={() => act('start_review', undefined, 'Review started')}>Start review</button>}
          {['submitted', 'under_review'].includes(row.status) && row.can_review && <button type="button" className="primary" onClick={() => setReviewing(true)}>Record review</button>}
          {row.status === 'revise_resubmit' && <button type="button" className="primary" disabled={busy} onClick={() => act('resubmit', undefined, `Revision ${row.revision + 1} opened`)}>Start revision {row.revision + 1}</button>}
        </div>
      )}>
      <div className="stack">
        <div>
          <span className={`badge ${tone(row.status)}`}>{STATUS[row.status]}</span>
          {row.overdue && <span className="badge bad" style={{ marginLeft: 6 }}>Review overdue</span>}
        </div>
        <dl className="small" style={{ display: 'grid', gridTemplateColumns: 'max-content 1fr', gap: '4px 12px', margin: 0 }}>
          <dt className="muted">Type</dt><dd>{KINDS[row.kind]}</dd>
          <dt className="muted">Spec section</dt><dd>{row.spec_section || '—'}</dd>
          <dt className="muted">Submitted by</dt><dd>{[row.vendor_name, row.submitter_name].filter(Boolean).join(', ') || '—'}</dd>
          <dt className="muted">Reviewers</dt><dd>{(row.reviewer_names || []).join(', ') || '—'}</dd>
          <dt className="muted">Approver</dt><dd>{row.approver_name || '—'}</dd>
          <dt className="muted">Due</dt><dd>{row.due_date ? formatDate(row.due_date) : '—'}</dd>
          <dt className="muted">Ball in court</dt>
          <dd>{canEdit && !closed ? (
            <select value={row.ball_in_court} disabled={busy} aria-label="Ball in court" onChange={(e) => act('ball', e.target.value, 'Ball in court moved')}>
              {Object.entries(BALL).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
            </select>) : BALL[row.ball_in_court]}</dd>
        </dl>
        {row.description && <p className="small" style={{ whiteSpace: 'pre-wrap', margin: 0 }}>{row.description}</p>}

        <h3 style={{ margin: '8px 0 0' }}>Revisions</h3>
        {!detail ? <p className="muted small">Loading</p> : detail.revisions.map((r: any) => (
          <div key={r.revision} className="card" style={{ padding: 12 }}>
            <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
              <b>Rev {r.revision}{r.revision === row.revision && ' (current)'}</b>
              {r.outcome ? <span className={`badge ${tone(r.outcome)}`}>{STATUS[r.outcome]}</span> : <span className="muted small">{r.submitted_at ? 'Waiting for review' : 'Not submitted yet'}</span>}
            </div>
            {r.submitted_at && <div className="muted small">Submitted {formatDate(r.submitted_at)}{r.submitted_by_name && ` by ${r.submitted_by_name}`}</div>}
            {r.notes && <div className="small">{r.notes}</div>}
            <FileLinks paths={r.files} urls={urls} />
            {r.review_note && <div className="small" style={{ marginTop: 6 }}><b>Review comments:</b> {r.review_note}</div>}
            {r.reviewed_at && <div className="muted small">Reviewed {formatDate(r.reviewed_at)}{r.reviewed_by_name && ` by ${r.reviewed_by_name}`}</div>}
          </div>
        ))}

        {detail?.transmittals?.length > 0 && (
          <>
            <h3 style={{ margin: '8px 0 0' }}>Transmittals</h3>
            <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
              {detail.transmittals.map((t: any) => (
                <li key={t.id + t.revision}>{trCode(t.number)} {t.subject}, rev {t.revision}, {TRANSMITTAL_PURPOSES[t.purpose]?.toLowerCase()}, {formatDate(t.sent_on)} to {(t.recipients || []).map((x: any) => x.name).join(', ')}</li>
              ))}
            </ul>
          </>
        )}

        <h3 style={{ margin: '8px 0 0' }}>History</h3>
        {detail && (
          <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
            {detail.events.map((e: any, i: number) => (
              <li key={i}><b>{ACTION_WORD[e.action] || e.action}</b> (rev {e.revision}) {formatDate(e.at)}{e.by_name && `, ${e.by_name}`}{e.note && <div className="muted">{e.note}</div>}</li>
            ))}
          </ul>
        )}
      </div>
      {reviewing && <ReviewForm row={row} onClose={() => setReviewing(false)} onSaved={reload} />}
      {sending && <TransmittalModal projectId={row.project_id} people={people}
        items={{ submittal_ids: [row.id], labels: [`${row.code} rev ${row.revision} ${row.title}`] }}
        defaultPurpose={['draft', 'submitted', 'under_review'].includes(row.status) ? 'for_review' : 'returned_reviewed'}
        defaultSubject={`${row.code} ${row.title}`}
        onClose={() => setSending(false)} onSaved={async () => { await loadDetail(); }} />}
    </Drawer>
  );
}

function ReviewForm({ row, onClose, onSaved }: { row: any; onClose: () => void; onSaved: () => Promise<void> }) {
  const options = row.can_decide ? ['approved', 'approved_as_noted', 'revise_resubmit', 'rejected'] : ['revise_resubmit'];
  const [outcome, setOutcome] = useState(options[0]);
  const [note, setNote] = useState('');
  const { busy, run } = useSubmit();
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('projects', 'submittal_action', { p_id: row.id, p_action: outcome, p_note: note });
        toast.success(`${row.code} ${STATUS[outcome].toLowerCase()}`);
        await onSaved();
        onClose();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title={`Review ${row.code} rev ${row.revision}`} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <p><b>{row.title}</b></p>
        <label>Outcome<select value={outcome} onChange={(e) => setOutcome(e.target.value)}>
          {options.map((o) => <option key={o} value={o}>{STATUS[o]}</option>)}
        </select></label>
        {!row.can_decide && <p className="muted small">Only the approver or the project manager can approve or reject. You can return it for revision.</p>}
        <label>Review comments<textarea rows={5} value={note} onChange={(e) => setNote(e.target.value)} maxLength={5000}
          required={outcome !== 'approved'} placeholder={outcome === 'approved' ? 'Optional' : 'What needs to change or be noted'} /></label>
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>Save review</button>
        </div>
      </form>
    </Modal>
  );
}

function SubmittalForm({ row, projects, people, vendors, onClose, onSaved }: {
  row: any; projects: any[]; people: any[]; vendors: any[]; onClose: () => void; onSaved: (id: string) => Promise<void>;
}) {
  const [form, setForm] = useState({
    project: row.project_id || '', spec: row.spec_section || '', title: row.title || '', kind: row.kind || 'shop_drawing', description: row.description || '',
    vendor: row.vendor_id || '', submitter: row.submitter_name || '', approver: row.approver_id || '', due: row.due_date || '', ball: row.ball_in_court || 'submitter'
  });
  const [reviewers, setReviewers] = useState<string[]>(row.reviewer_ids || []);
  const [files, setFiles] = useState<string[]>(row.files || []);
  const [notes, setNotes] = useState('');
  const { busy, run } = useSubmit();
  const draft = !row.id || row.status === 'draft';
  const set = (key: string) => (e: any) => setForm({ ...form, [key]: e.target.value });
  const toggle = (id: string) => setReviewers(reviewers.includes(id) ? reviewers.filter((r) => r !== id) : [...reviewers, id]);
  const save = (e: FormEvent) => {
    e.preventDefault();
    if (!form.project) { toast.error('Pick the project'); return; }
    run(async () => {
      try {
        const data: Record<string, unknown> = {
          spec_section: form.spec, title: form.title, kind: form.kind, description: form.description, vendor_id: form.vendor || null,
          submitter_name: form.submitter, reviewer_ids: reviewers, approver_id: form.approver || null, due_date: form.due || null, ball_in_court: form.ball
        };
        if (draft) { data.files = files; if (!row.id || notes) data.notes = notes; }
        const id: string = await rpc('projects', 'save_submittal', { p_project: form.project, p_id: row.id || null, p_data: data });
        toast.success('Submittal saved');
        onClose();
        await onSaved(id);
      } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title={row.id ? `Edit ${row.code}` : 'New submittal'} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        {!row.id && (
          <label>Project<select value={form.project} onChange={(e) => { setForm({ ...form, project: e.target.value }); setFiles([]); }} required>
            <option value="">Pick a project</option>
            {projects.map((p) => <option key={p.id} value={p.id}>{p.number} {p.name}</option>)}
          </select></label>
        )}
        <div className="form-grid">
          <label>Spec section<input value={form.spec} onChange={set('spec')} maxLength={40} placeholder="05 12 00" /></label>
          <label>Type<select value={form.kind} onChange={set('kind')}>
            {Object.entries(KINDS).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
          </select></label>
        </div>
        <label>Title<input value={form.title} onChange={set('title')} required maxLength={200} placeholder="Structural steel connection details" /></label>
        <div className="form-grid">
          <label>Subcontractor or supplier<select value={form.vendor} onChange={set('vendor')}>
            <option value="">Not on the supplier list</option>
            {vendors.map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}
          </select></label>
          <label>Contact or company name<input value={form.submitter} onChange={set('submitter')} maxLength={200} placeholder="Acme Steel, J. Patel" /></label>
          <label>Approver<select value={form.approver} onChange={set('approver')}>
            <option value="">Nobody named</option>
            {people.map((p) => <option key={p.user_id} value={p.user_id}>{p.name || p.email}</option>)}
          </select></label>
          <label>Review due<input type="date" value={form.due} onChange={set('due')} /></label>
          <label>Ball in court<select value={form.ball} onChange={set('ball')}>
            {Object.entries(BALL).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
          </select></label>
        </div>
        <fieldset style={{ border: 0, padding: 0, margin: 0 }}>
          <legend className="small"><b>Reviewers</b></legend>
          <div style={{ display: 'flex', gap: '6px 16px', flexWrap: 'wrap' }}>
            {people.map((p) => (
              <label key={p.user_id} className="small"><input type="checkbox" checked={reviewers.includes(p.user_id)} onChange={() => toggle(p.user_id)} /> {p.name || p.email}</label>
            ))}
          </div>
        </fieldset>
        <label>Description<textarea rows={3} value={form.description} onChange={set('description')} maxLength={5000} /></label>
        {draft ? (
          <>
            <FilePicker projectId={form.project} files={files} setFiles={setFiles} label={`Files for rev ${row.revision ?? 0}`} />
            {!form.project && <p className="muted small">Pick the project to attach files.</p>}
            <label>Revision notes<input value={notes} onChange={(e) => setNotes(e.target.value)} maxLength={2000} placeholder={row.id ? 'Leave blank to keep the notes' : 'First issue'} /></label>
          </>
        ) : <p className="muted small">Files are fixed once a revision is submitted. Start a new revision to send new files.</p>}
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}
