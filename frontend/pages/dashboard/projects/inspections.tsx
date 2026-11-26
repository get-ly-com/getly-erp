import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { FileLinks, FilePicker, removeProjectFiles, useFileUrls } from '@/components/ProjectFiles';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import ps from '@/styles/projects.module.css';
import { formatDate, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Site inspections with checklists (migration 920). Follows submittals (899) and snags (750):
// failed items can raise snags on the RFIs & snags page.
export default function Inspections() {
  return <AppShell><InspectionsApp /></AppShell>;
}

const CATEGORIES: Record<string, string> = {
  quality: 'Quality', safety: 'Safety', handover: 'Handover', environmental: 'Environmental', fire: 'Fire', electrical: 'Electrical',
  plumbing: 'Plumbing', structural: 'Structural', other: 'Other'
};
const STATUS: Record<string, string> = { scheduled: 'Scheduled', in_progress: 'In progress', completed: 'Completed', cancelled: 'Cancelled' };
const RESULT: Record<string, string> = { pass: 'Passed', fail: 'Failed', pass_with_actions: 'Passed with actions' };
const KINDS: Record<string, string> = { check: 'Pass / fail', yes_no: 'Yes / no', number: 'Number', text: 'Text' };
const resultTone = (r: string) => (r === 'pass' ? 'good' : r === 'fail' ? 'bad' : r === 'pass_with_actions' ? 'warn' : '');

function InspectionsApp() {
  const router = useRouter();
  const [projects, setProjects] = useState<any[] | null>(null);
  const [projectId, setProjectId] = useState('');
  const [people, setPeople] = useState<any[]>([]);
  const [data, setData] = useState<any>(null);
  const [tab, setTab] = useState<'inspections' | 'templates'>('inspections');
  const [status, setStatus] = useState('open');
  const [search, setSearch] = useState('');
  const [booking, setBooking] = useState<any>(null);
  const [editingTpl, setEditingTpl] = useState<any>(null);
  const [openId, setOpenId] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (!router.isReady) return;
    rpc('projects', 'construction_projects').then((list: any[]) => {
      setProjects(list);
      const wanted = typeof router.query.project === 'string' ? router.query.project : '';
      setProjectId(list.find((p) => p.id === wanted)?.id || '');
      if (typeof router.query.inspection === 'string') { setOpenId(router.query.inspection); setStatus('all'); }
    }).catch((err) => setError(err.message));
    rpc('projects', 'people_list').then((list: any[]) => setPeople(list || [])).catch(() => setPeople([]));
  }, [router.isReady]);

  const pickProject = (id: string) => {
    setProjectId(id);
    router.replace({ pathname: router.pathname, query: id ? { project: id } : {} }, undefined, { shallow: true });
  };
  const load = async (id = projectId) => {
    try { setData(await rpc('projects', 'inspections_list', { p_project: id || null })); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { if (projects) { setData(null); load(projectId); } }, [projectId, projects]);

  const all: any[] = data?.inspections || [];
  const rows = useMemo(() => {
    const q = search.trim().toLowerCase();
    return all.filter((r) => (status === 'all' ? true : status === 'open' ? ['scheduled', 'in_progress'].includes(r.status)
      : status === 'failed' ? r.result === 'fail' : r.status === status)
      && (!q || [r.code, r.title, r.location, r.inspector_name, r.template_name].some((v) => (v || '').toLowerCase().includes(q))));
  }, [all, status, search]);
  const current = all.find((r) => r.id === openId) || null;
  const closeDrawer = () => {
    setOpenId('');
    if (router.query.inspection) router.replace({ pathname: router.pathname, query: projectId ? { project: projectId } : {} }, undefined, { shallow: true });
  };
  const templates: any[] = data?.templates || [];

  const install = (key: string) => run(async () => {
    try { await rpc('projects', 'inspection_starter_install', { p_key: key }); toast.success('Template added'); await load(); } catch (err: any) { toast.error(err.message); }
  });
  const deleteTpl = async (t: any) => {
    if (!(await confirmDialog(`Delete the template "${t.name}"? Inspections already made from it keep their checklist.`))) return;
    run(async () => {
      try { await rpc('projects', 'inspection_template_delete', { p_id: t.id }); toast.success('Template deleted'); await load(); } catch (err: any) { toast.error(err.message); }
    });
  };

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Site inspections</h1>
          <p className="muted">Book inspections, work through the checklist on site, sign them off and turn failed items into snags.</p>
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
            <div className="card"><span className="muted">Open</span><strong>{all.filter((r) => ['scheduled', 'in_progress'].includes(r.status)).length}</strong></div>
            <div className="card"><span className="muted">Overdue</span><strong>{all.filter((r) => r.overdue).length}</strong></div>
            <div className="card"><span className="muted">Failed</span><strong>{all.filter((r) => r.result === 'fail').length}</strong></div>
            <div className="card"><span className="muted">Passed</span><strong>{all.filter((r) => r.result === 'pass' || r.result === 'pass_with_actions').length} of {all.filter((r) => r.status === 'completed').length}</strong></div>
          </div>
          <div className={ps.toolbar}>
            <div className={ps.segmented} role="group" aria-label="View">
              <button type="button" aria-pressed={tab === 'inspections'} onClick={() => setTab('inspections')}>Inspections</button>
              <button type="button" aria-pressed={tab === 'templates'} onClick={() => setTab('templates')}>Checklist templates ({templates.length})</button>
            </div>
            {tab === 'inspections' && <>
              <input type="search" placeholder="Search number, title, location or inspector" value={search} onChange={(e) => setSearch(e.target.value)} aria-label="Search inspections" />
              <select value={status} onChange={(e) => setStatus(e.target.value)} aria-label="Status">
                <option value="open">Open</option>
                <option value="failed">Failed</option>
                <option value="all">All statuses</option>
                {Object.entries(STATUS).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
              </select>
            </>}
            {data.can_edit && (tab === 'inspections'
              ? <button type="button" className="primary" style={{ marginLeft: 'auto' }} onClick={() => setBooking({ project_id: projectId })}>Book inspection</button>
              : <button type="button" className="primary" style={{ marginLeft: 'auto' }} onClick={() => setEditingTpl({ category: 'quality', items: [{ text: '', kind: 'check', required: true }] })}>New template</button>)}
          </div>

          {tab === 'templates' ? (
            <>
              {data.can_edit && (data.starters || []).some((s: any) => !s.installed) && (
                <div className="card">
                  <h3 style={{ marginTop: 0 }}>Starter checklists</h3>
                  <p className="muted small">Add one and change it to suit your site.</p>
                  <div style={{ display: 'grid', gap: 8, gridTemplateColumns: 'repeat(auto-fit, minmax(220px, 1fr))' }}>
                    {data.starters.filter((s: any) => !s.installed).map((s: any) => (
                      <div key={s.key} className="card" style={{ padding: 12 }}>
                        <b>{s.name}</b>
                        <div className="muted small">{CATEGORIES[s.category]}, {s.items} items</div>
                        <p className="small">{s.description}</p>
                        <button type="button" disabled={busy} onClick={() => install(s.key)}>Add template</button>
                      </div>
                    ))}
                  </div>
                </div>
              )}
              {templates.length === 0 ? (
                <div className="card"><EmptyState icon="projects" title="No checklist templates yet" line="Add a starter above or make your own." /></div>
              ) : (
                <div className="card table-wrap">
                  <table>
                    <thead><tr><th>Template</th><th>Type</th><th>Items</th><th>Used</th><th /></tr></thead>
                    <tbody>
                      {templates.map((t) => (
                        <tr key={t.id} style={{ opacity: t.archived ? 0.6 : 1 }}>
                          <td><b>{t.name}</b>{t.archived && <span className="badge" style={{ marginLeft: 6 }}>Archived</span>}<div className="muted small">{t.description}</div></td>
                          <td>{CATEGORIES[t.category]}</td>
                          <td>{(t.items || []).length}</td>
                          <td>{t.uses}</td>
                          <td style={{ whiteSpace: 'nowrap', textAlign: 'right' }}>
                            {data.can_edit && <button type="button" onClick={() => setEditingTpl(t)}>Edit</button>}{' '}
                            {t.can_delete && <button type="button" disabled={busy} onClick={() => deleteTpl(t)}>Delete</button>}
                          </td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
            </>
          ) : rows.length === 0 ? (
            <div className="card"><EmptyState icon="projects" title={all.length ? 'Nothing matches' : 'No inspections yet'}
              line={all.length ? 'Try another status or search.' : 'Book an inspection from a checklist template, then fill it in on site from your phone.'} /></div>
          ) : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>No.</th>{!projectId && <th>Project</th>}<th>Inspection</th><th>Inspector</th><th>Date</th><th>Progress</th><th>Status</th></tr></thead>
                <tbody>
                  {rows.map((r) => (
                    <tr key={r.id} onClick={() => setOpenId(r.id)} style={{ cursor: 'pointer' }}>
                      <td style={{ whiteSpace: 'nowrap' }}><button type="button" className="link" onClick={() => setOpenId(r.id)}>{r.code}</button></td>
                      {!projectId && <td className="small">{r.project_number}<div className="muted">{r.project_name}</div></td>}
                      <td><b>{r.title}</b><div className="muted small">{[CATEGORIES[r.category], r.location].filter(Boolean).join(' · ')}</div></td>
                      <td>{r.inspector_name || <span className="muted">Not set</span>}</td>
                      <td style={{ whiteSpace: 'nowrap' }}>{r.completed_at ? formatDate(r.completed_at) : r.scheduled_on ? formatDate(r.scheduled_on) : '—'}
                        {r.overdue && <span className="badge bad" style={{ marginLeft: 4 }}>Overdue</span>}</td>
                      <td className="small" style={{ whiteSpace: 'nowrap' }}>{r.counts.answered} of {r.counts.total}
                        {r.counts.failed > 0 && <div className="muted">{r.counts.failed} failed</div>}</td>
                      <td>{r.result ? <span className={`badge ${resultTone(r.result)}`}>{RESULT[r.result]}</span> : <span className="badge">{STATUS[r.status]}</span>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          <InspectionDrawer row={current} canEdit={data.can_edit} people={people} onClose={closeDrawer} reload={load} />
          {booking && <BookForm row={booking} projects={projects || []} people={people} templates={templates.filter((t) => !t.archived)}
            onClose={() => setBooking(null)} onSaved={async (id) => { await load(); setOpenId(id); }} />}
          {editingTpl && <TemplateForm row={editingTpl} onClose={() => setEditingTpl(null)} onSaved={load} />}
        </>
      )}
    </div>
  );
}

function InspectionDrawer({ row, canEdit, people, onClose, reload }: {
  row: any; canEdit: boolean; people: any[]; onClose: () => void; reload: () => Promise<void>;
}) {
  const [detail, setDetail] = useState<any>(null);
  const [answers, setAnswers] = useState<Record<string, { answer?: any; note?: string }>>({});
  const [summary, setSummary] = useState('');
  const [dirty, setDirty] = useState(false);
  const [signing, setSigning] = useState(false);
  const [editing, setEditing] = useState(false);
  const { busy, run } = useSubmit();
  const loadDetail = () => row && rpc('projects', 'inspection_detail', { p_id: row.id }).then((d: any) => {
    setDetail(d);
    const a: Record<string, any> = {};
    for (const x of d.items || []) a[x.id] = { answer: x.answer ?? '', note: x.note || '' };
    setAnswers(a);
    setSummary(d.summary || '');
    setDirty(false);
  }).catch((err) => toast.error(err.message));
  useEffect(() => { setDetail(null); if (row) loadDetail(); }, [row?.id, row?.updated_at]);
  const urls = useFileUrls(detail?.photos || []);
  if (!row) return null;

  const open = ['scheduled', 'in_progress'].includes(row.status);
  const answerable = canEdit && open;
  const setAnswer = (id: string, patch: any) => { setAnswers({ ...answers, [id]: { ...answers[id], ...patch } }); setDirty(true); };
  const payload = () => {
    const out: Record<string, any> = {};
    for (const [id, a] of Object.entries(answers)) out[id] = { answer: a.answer === '' ? null : a.answer, note: a.note || null };
    return out;
  };
  const saveProgress = () => run(async () => {
    try {
      await rpc('projects', 'inspection_answer', { p_id: row.id, p_answers: payload(), p_summary: summary });
      toast.success('Progress saved');
      await reload();
    } catch (err: any) { toast.error(err.message); }
  });
  const act = (action: string, done: string) => run(async () => {
    try { await rpc('projects', 'inspection_action', { p_id: row.id, p_action: action }); toast.success(done); await reload(); } catch (err: any) { toast.error(err.message); }
  });
  const remove = async () => {
    if (!(await confirmDialog(`Delete ${row.code}? Its photos are removed too. Snags raised from it stay.`))) return;
    run(async () => {
      try {
        const res: any = await rpc('projects', 'inspection_delete', { p_id: row.id });
        await removeProjectFiles(res.files || []);
        toast.success('Inspection deleted');
        onClose();
        await reload();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  const raiseSnags = () => run(async () => {
    try {
      const res: any = await rpc('projects', 'inspection_raise_snags', { p_id: row.id, p_assignee: null, p_due: null });
      toast.success(`${res.snags_raised} snag${res.snags_raised === 1 ? '' : 's'} raised`);
      await reload();
    } catch (err: any) { toast.error(err.message); }
  });
  const toggleClient = () => run(async () => {
    try {
      await rpc('projects', 'inspection_save', { p_project: row.project_id, p_id: row.id, p_data: { client_visible: !row.client_visible } });
      toast.success(row.client_visible ? 'Hidden from the client view' : 'Shown on the client view');
      await reload();
    } catch (err: any) { toast.error(err.message); }
  });

  // Group items by section, keeping their order
  const sections: { name: string; items: any[] }[] = [];
  for (const x of detail?.items || []) {
    const name = x.section || 'Checklist';
    const last = sections[sections.length - 1];
    if (last && last.name === name) last.items.push(x); else sections.push({ name, items: [x] });
  }
  const failedNoSnag = (detail?.items || []).filter((x: any) => x.kind === 'check' && x.answer === 'fail' && !x.snag_id).length;

  return (
    <Drawer open title={`${row.code} ${row.title}`} subtitle={`${row.project_number} ${row.project_name}${row.location ? ` · ${row.location}` : ''}`} onClose={onClose} width={640}
      footer={canEdit && (
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', justifyContent: 'flex-end' }}>
          {row.can_manage && <button type="button" disabled={busy} onClick={remove}>Delete</button>}
          {open && row.can_manage && <button type="button" disabled={busy} onClick={() => act('cancel', 'Inspection cancelled')}>Cancel inspection</button>}
          {row.status === 'cancelled' && <button type="button" disabled={busy} onClick={() => act('restore', 'Inspection restored')}>Restore</button>}
          {open && <button type="button" onClick={() => setEditing(true)}>Edit details</button>}
          {row.status === 'completed' && <button type="button" disabled={busy} onClick={toggleClient}>{row.client_visible ? 'Hide from client' : 'Show to client'}</button>}
          {row.status === 'completed' && row.can_manage &&
            <button type="button" disabled={busy} onClick={() => act('reopen', 'Inspection reopened')}>Reopen</button>}
          {row.status !== 'cancelled' && failedNoSnag > 0 && row.status === 'completed' && <button type="button" disabled={busy} onClick={raiseSnags}>Raise {failedNoSnag} snag{failedNoSnag === 1 ? '' : 's'}</button>}
          {answerable && <button type="button" disabled={busy || !dirty} onClick={saveProgress}>Save progress</button>}
          {answerable && <button type="button" className="primary" disabled={busy} onClick={() => setSigning(true)}>Sign off</button>}
        </div>
      )}>
      <div className="stack">
        <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
          {row.result ? <span className={`badge ${resultTone(row.result)}`}>{RESULT[row.result]}</span> : <span className="badge">{STATUS[row.status]}</span>}
          {row.overdue && <span className="badge bad">Overdue</span>}
          {row.client_visible && <span className="badge">On the client view</span>}
        </div>
        <dl className="small" style={{ display: 'grid', gridTemplateColumns: 'max-content 1fr', gap: '4px 12px', margin: 0 }}>
          <dt className="muted">Type</dt><dd>{CATEGORIES[row.category]}</dd>
          <dt className="muted">Inspector</dt><dd>{row.inspector_name || '—'}</dd>
          <dt className="muted">Booked for</dt><dd>{row.scheduled_on ? formatDate(row.scheduled_on) : '—'}</dd>
          {row.template_name && <><dt className="muted">Template</dt><dd>{row.template_name}</dd></>}
          {row.completed_at && <><dt className="muted">Signed off</dt><dd>{formatDate(row.completed_at)} by {row.signed_name}{row.completed_by_name && ` (recorded by ${row.completed_by_name})`}</dd></>}
        </dl>
        {!detail ? <p className="muted small">Loading</p> : (
          <>
            <p className="small" style={{ margin: 0 }}><b>{detail.counts.answered} of {detail.counts.total}</b> answered{detail.counts.failed > 0 && `, ${detail.counts.failed} failed`}
              {detail.counts.missing_required > 0 && open && <span className="muted">, {detail.counts.missing_required} required still to answer</span>}</p>
            {sections.map((sec) => (
              <div key={sec.name} className="stack" style={{ gap: 8 }}>
                <h3 style={{ margin: '8px 0 0' }}>{sec.name}</h3>
                {sec.items.map((x) => (
                  <div key={x.id} className="card" style={{ padding: 12, display: 'grid', gap: 6 }}>
                    <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
                      <span>{x.text}{x.required && <span className="muted" aria-label="required"> *</span>}</span>
                      {x.snag_id && <Link className="badge warn" href={`/dashboard/projects/site-issues?project=${row.project_id}`}>Snag {x.snag_number}{x.snag_status ? `, ${x.snag_status}` : ''}</Link>}
                    </div>
                    {answerable ? (
                      <>
                        <AnswerInput item={x} value={answers[x.id]?.answer ?? ''} onChange={(v) => setAnswer(x.id, { answer: v })} />
                        {(answers[x.id]?.answer === 'fail' || answers[x.id]?.answer === 'no' || answers[x.id]?.note) &&
                          <input value={answers[x.id]?.note || ''} maxLength={1000} placeholder="What is wrong, where" aria-label="Note" onChange={(e) => setAnswer(x.id, { note: e.target.value })} />}
                      </>
                    ) : (
                      <div className="small"><AnswerText item={x} />{x.note && <div className="muted">{x.note}</div>}</div>
                    )}
                  </div>
                ))}
              </div>
            ))}
            {answerable ? (
              <label>Summary<textarea rows={3} value={summary} maxLength={5000} onChange={(e) => { setSummary(e.target.value); setDirty(true); }} placeholder="Overall findings" /></label>
            ) : detail.summary ? <p className="small" style={{ whiteSpace: 'pre-wrap', margin: 0 }}><b>Summary:</b> {detail.summary}</p> : null}
            {(detail.photos || []).length > 0 && <><h3 style={{ margin: '8px 0 0' }}>Photos</h3><FileLinks paths={detail.photos} urls={urls} /></>}
          </>
        )}
      </div>
      {signing && detail && <SignOffForm row={row} detail={detail} people={people}
        answers={payload()} summary={summary} onClose={() => setSigning(false)} onSaved={reload} />}
      {editing && <BookForm row={{ ...row, items: detail?.items, photos: detail?.photos }} projects={[]} people={people} templates={[]}
        onClose={() => setEditing(false)} onSaved={async () => { await reload(); }} />}
    </Drawer>
  );
}

function AnswerInput({ item, value, onChange }: { item: any; value: any; onChange: (v: any) => void }) {
  if (item.kind === 'check' || item.kind === 'yes_no') {
    const opts = item.kind === 'check' ? [['pass', 'Pass'], ['fail', 'Fail'], ['na', 'N/A']] : [['yes', 'Yes'], ['no', 'No'], ['na', 'N/A']];
    return (
      <div className={ps.segmented} role="group" aria-label={item.text}>
        {opts.map(([v, l]) => <button key={v} type="button" aria-pressed={value === v} onClick={() => onChange(value === v ? '' : v)}>{l}</button>)}
      </div>
    );
  }
  if (item.kind === 'number') return <input type="number" step="any" value={value} onChange={(e) => onChange(e.target.value)} aria-label={item.text} style={{ maxWidth: 160 }} />;
  return <input value={value} maxLength={1000} onChange={(e) => onChange(e.target.value)} aria-label={item.text} />;
}

function AnswerText({ item }: { item: any }) {
  const a = item.answer;
  if (a === undefined || a === null || a === '') return <span className="muted">Not answered</span>;
  if (item.kind === 'check') return <span className={`badge ${a === 'pass' ? 'good' : a === 'fail' ? 'bad' : ''}`}>{a === 'pass' ? 'Pass' : a === 'fail' ? 'Fail' : 'N/A'}</span>;
  if (item.kind === 'yes_no') return <span className="badge">{a === 'yes' ? 'Yes' : a === 'no' ? 'No' : 'N/A'}</span>;
  return <span>{String(a)}</span>;
}

function SignOffForm({ row, detail, people, answers, summary, onClose, onSaved }: {
  row: any; detail: any; people: any[]; answers: any; summary: string; onClose: () => void; onSaved: () => Promise<void>;
}) {
  const failed = Object.entries(answers).filter(([id, a]: any) => a.answer === 'fail' && detail.items.find((x: any) => x.id === id)?.kind === 'check').length;
  const [signed, setSigned] = useState('');
  const [result, setResult] = useState('fail');
  const [snags, setSnags] = useState(true);
  const [assignee, setAssignee] = useState('');
  const [due, setDue] = useState('');
  const { busy, run } = useSubmit();
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const res: any = await rpc('projects', 'inspection_complete', {
          p_id: row.id,
          p_data: { answers, summary, signed_name: signed, result: failed ? result : 'pass', raise_snags: failed > 0 && snags, snag_assignee: assignee || null, snag_due: due || null }
        });
        toast.success(`${row.code} ${RESULT[res.result].toLowerCase()}${res.snags_raised ? `, ${res.snags_raised} snag${res.snags_raised === 1 ? '' : 's'} raised` : ''}`);
        onClose();
        await onSaved();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title={`Sign off ${row.code}`} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <p style={{ margin: 0 }}>{failed === 0 ? 'Every checked item passed or does not apply. The inspection will be recorded as passed.'
          : `${failed} item${failed === 1 ? '' : 's'} failed.`}</p>
        {failed > 0 && <>
          <label>Result<select value={result} onChange={(e) => setResult(e.target.value)}>
            <option value="fail">Failed, needs another inspection</option>
            <option value="pass_with_actions">Passed with actions to close out</option>
          </select></label>
          <label className="small"><input type="checkbox" checked={snags} onChange={(e) => setSnags(e.target.checked)} /> Raise a snag for each failed item</label>
          {snags && (
            <div className="form-grid">
              <label>Snags assigned to<select value={assignee} onChange={(e) => setAssignee(e.target.value)}>
                <option value="">Nobody yet</option>
                {people.map((p) => <option key={p.user_id} value={p.user_id}>{p.name || p.email}</option>)}
              </select></label>
              <label>Snags due<input type="date" value={due} min={today()} onChange={(e) => setDue(e.target.value)} /></label>
            </div>
          )}
        </>}
        <label>Signed off by<input value={signed} onChange={(e) => setSigned(e.target.value)} required maxLength={200} placeholder="Full name of the inspector" /></label>
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>Sign off</button>
        </div>
      </form>
    </Modal>
  );
}

// Book a new inspection (from a template or a blank checklist), or edit an open one's details and checklist
function BookForm({ row, projects, people, templates, onClose, onSaved }: {
  row: any; projects: any[]; people: any[]; templates: any[]; onClose: () => void; onSaved: (id: string) => Promise<void>;
}) {
  const [form, setForm] = useState({
    project: row.project_id || '', template: '', title: row.title || '', category: row.category || 'quality', location: row.location || '',
    inspector: row.inspector_id || '', date: row.scheduled_on || today()
  });
  const [items, setItems] = useState<any[]>(row.items || []);
  const [photos, setPhotos] = useState<string[]>(row.photos || []);
  const [custom, setCustom] = useState(!!row.id);
  const { busy, run } = useSubmit();
  const set = (key: string) => (e: any) => setForm({ ...form, [key]: e.target.value });
  const pickTemplate = (id: string) => {
    const t = templates.find((x) => x.id === id);
    setForm({ ...form, template: id, title: form.title || t?.name || '', category: t?.category || form.category });
    setCustom(!t);
    if (!t && items.length === 0) setItems([{ text: '', kind: 'check', required: true }]);
  };
  const save = (e: FormEvent) => {
    e.preventDefault();
    if (!form.project) { toast.error('Pick the project'); return; }
    run(async () => {
      try {
        const data: Record<string, unknown> = {
          title: form.title, category: form.category, location: form.location, inspector_id: form.inspector || null, scheduled_on: form.date || null, photos
        };
        if (!row.id && form.template) data.template_id = form.template;
        if (custom) data.items = items.filter((x) => (x.text || '').trim());
        const id: string = await rpc('projects', 'inspection_save', { p_project: form.project, p_id: row.id || null, p_data: data });
        toast.success(row.id ? 'Inspection saved' : 'Inspection booked');
        onClose();
        await onSaved(id);
      } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title={row.id ? `Edit ${row.code}` : 'Book an inspection'} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        {!row.id && (
          <>
            <label>Project<select value={form.project} onChange={(e) => { setForm({ ...form, project: e.target.value }); setPhotos([]); }} required>
              <option value="">Pick a project</option>
              {projects.map((p) => <option key={p.id} value={p.id}>{p.number} {p.name}</option>)}
            </select></label>
            <label>Checklist<select value={form.template} onChange={(e) => pickTemplate(e.target.value)}>
              <option value="">My own checklist</option>
              {templates.map((t) => <option key={t.id} value={t.id}>{t.name} ({(t.items || []).length} items)</option>)}
            </select></label>
          </>
        )}
        <label>Title<input value={form.title} onChange={set('title')} required={!form.template} maxLength={200} placeholder={form.template ? 'Uses the template name' : 'Pre-pour check, level 2 slab'} /></label>
        <div className="form-grid">
          <label>Type<select value={form.category} onChange={set('category')}>
            {Object.entries(CATEGORIES).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
          </select></label>
          <label>Location<input value={form.location} onChange={set('location')} maxLength={200} placeholder="Block B, level 2" /></label>
          <label>Inspector<select value={form.inspector} onChange={set('inspector')}>
            <option value="">Not decided</option>
            {people.map((p) => <option key={p.user_id} value={p.user_id}>{p.name || p.email}</option>)}
          </select></label>
          <label>Date<input type="date" value={form.date} onChange={set('date')} /></label>
        </div>
        {custom && <ItemsEditor items={items} setItems={setItems} />}
        {row.id && !custom && <button type="button" onClick={() => setCustom(true)}>Change the checklist</button>}
        <FilePicker projectId={form.project} files={photos} setFiles={setPhotos} label="Photos and documents" />
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>{row.id ? 'Save' : 'Book inspection'}</button>
        </div>
      </form>
    </Modal>
  );
}

function ItemsEditor({ items, setItems }: { items: any[]; setItems: (x: any[]) => void }) {
  const patch = (i: number, p: any) => setItems(items.map((x, n) => (n === i ? { ...x, ...p } : x)));
  const move = (i: number, d: number) => {
    const j = i + d;
    if (j < 0 || j >= items.length) return;
    const next = [...items];
    [next[i], next[j]] = [next[j], next[i]];
    setItems(next);
  };
  return (
    <fieldset style={{ border: 0, padding: 0, margin: 0 }} className="stack">
      <legend className="small"><b>Checklist items</b></legend>
      {items.map((x, i) => (
        <div key={x.id || i} style={{ display: 'grid', gap: 6, gridTemplateColumns: 'minmax(0, 1fr)', borderBottom: '1px solid var(--border)', paddingBottom: 8 }}>
          <input value={x.text || ''} maxLength={300} placeholder="What to check" aria-label="Item" onChange={(e) => patch(i, { text: e.target.value })} />
          <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'center' }}>
            <input value={x.section || ''} maxLength={80} placeholder="Section" aria-label="Section" style={{ flex: '1 1 120px' }} onChange={(e) => patch(i, { section: e.target.value })} />
            <select value={x.kind || 'check'} aria-label="Answer type" onChange={(e) => patch(i, { kind: e.target.value })}>
              {Object.entries(KINDS).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
            </select>
            <label className="small"><input type="checkbox" checked={x.required ?? true} onChange={(e) => patch(i, { required: e.target.checked })} /> Required</label>
            <button type="button" className="link" onClick={() => move(i, -1)} aria-label="Move up">Up</button>
            <button type="button" className="link" onClick={() => move(i, 1)} aria-label="Move down">Down</button>
            <button type="button" className="link" onClick={() => setItems(items.filter((_, n) => n !== i))}>Remove</button>
          </div>
        </div>
      ))}
      {items.length < 150 && <button type="button" onClick={() => setItems([...items, { text: '', kind: 'check', required: true, section: items[items.length - 1]?.section || '' }])}>Add item</button>}
    </fieldset>
  );
}

function TemplateForm({ row, onClose, onSaved }: { row: any; onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState({ name: row.name || '', category: row.category || 'quality', description: row.description || '', archived: !!row.archived });
  const [items, setItems] = useState<any[]>(row.items || []);
  const { busy, run } = useSubmit();
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('projects', 'inspection_template_save', { p_id: row.id || null, p_data: { ...form, items: items.filter((x) => (x.text || '').trim()) } });
        toast.success('Template saved');
        onClose();
        await onSaved();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title={row.id ? `Edit ${row.name}` : 'New checklist template'} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <label>Name<input value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} required maxLength={120} placeholder="Drywall close-up check" /></label>
        <div className="form-grid">
          <label>Type<select value={form.category} onChange={(e) => setForm({ ...form, category: e.target.value })}>
            {Object.entries(CATEGORIES).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
          </select></label>
          {row.id && <label className="small" style={{ alignSelf: 'end' }}><input type="checkbox" checked={form.archived} onChange={(e) => setForm({ ...form, archived: e.target.checked })} /> Archived (not offered for new inspections)</label>}
        </div>
        <label>Description<input value={form.description} onChange={(e) => setForm({ ...form, description: e.target.value })} maxLength={2000} /></label>
        <ItemsEditor items={items} setItems={setItems} />
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>Save template</button>
        </div>
      </form>
    </Modal>
  );
}
