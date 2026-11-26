import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { FormEvent, useEffect, useRef, useState } from 'react';
import AppShell from '@/components/AppShell';
import DocsNav from '@/components/DocsNav';
import { Folder, Workspace, folderOptions, loadFolders } from '@/components/DocsForms';
import { DocsIcon, Pill, REQUEST_STATUS, ago, uploadFile, useDocsAccess } from '@/components/DocsUi';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { formatDate, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import d from '@/styles/docs.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function FileRequests() {
  return <AppShell><RequestsApp /></AppShell>;
}

type Show = 'open' | 'late' | 'mine' | 'done' | 'all';
const FILTERS: { key: Show; label: string }[] = [
  { key: 'open', label: 'Waiting' },
  { key: 'late', label: 'Overdue' },
  { key: 'mine', label: 'Asked of me' },
  { key: 'done', label: 'Received' },
  { key: 'all', label: 'All' }
];

const inDays = (n: number) => {
  const date = new Date();
  date.setDate(date.getDate() + n);
  return new Date(date.getTime() - date.getTimezoneOffset() * 60000).toISOString().slice(0, 10);
};

function RequestsApp() {
  const { canEdit } = useDocsAccess();
  const [list, setList] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [show, setShow] = useState<Show>('open');
  const [search, setSearch] = useState('');
  const [creating, setCreating] = useState(false);
  const [busyId, setBusyId] = useState<string | null>(null);
  const fileInput = useRef<HTMLInputElement>(null);
  const answering = useRef<any>(null);

  const load = async () => {
    try {
      setList(await rpc<any[]>('docs', 'requests_list'));
      setError('');
    } catch (err: any) {
      setError(err.message);
      setList([]);
    }
  };
  useEffect(() => {
    load();
  }, []);

  const now = today();
  const open = (list || []).filter((r) => r.status === 'open');
  const late = open.filter((r) => r.due_date && r.due_date < now);
  const mine = open.filter((r) => r.mine);
  const received = (list || []).filter((r) => r.status === 'done');

  const q = search.trim().toLowerCase();
  const searched = (list || []).filter((r) => !q || `${r.title} ${r.note || ''} ${r.workspace || ''} ${r.assignee_email || ''} ${r.asked_by || ''}`.toLowerCase().includes(q));
  const fits = (r: any, f: Show) =>
    f === 'open' ? r.status === 'open'
      : f === 'late' ? r.status === 'open' && !!r.due_date && r.due_date < now
        : f === 'mine' ? r.mine && r.status === 'open'
          : f === 'done' ? r.status === 'done' : true;
  const shown = searched.filter((r) => fits(r, show));
  const countOf = (f: Show) => searched.filter((r) => fits(r, f)).length;
  const clearFilters = () => { setSearch(''); setShow('all'); };

  const pick = (request: any) => {
    answering.current = request;
    fileInput.current?.click();
  };

  const answer = async (file?: File) => {
    const request = answering.current;
    if (!file || !request) return;
    setBusyId(request.id);
    try {
      await uploadFile(file, { request_id: request.id });
      toast.success('File sent', { detail: `${file.name} is filed in ${request.workspace}` });
      await load();
    } catch (err: any) {
      toast.error('File not sent', { detail: err.message });
    } finally {
      setBusyId(null);
      answering.current = null;
    }
  };

  const cancel = async (request: any) => {
    if (!(await confirmDialog(`Cancel the request “${request.title}”? The person asked will no longer see it.`))) return;
    setBusyId(request.id);
    try {
      await rpc('docs', 'request_cancel', { p_request: request.id });
      toast.info('Request cancelled', { detail: request.title });
      await load();
    } catch (err: any) {
      toast.error('Not cancelled', { detail: err.message });
    } finally {
      setBusyId(null);
    }
  };

  return (
    <div className={`stack ${d.page}`}>
      <DocsNav />
      <div className="page-head">
        <div>
          <h1>File requests</h1>
          <p className="muted">Ask someone on your team for a file. It lands in the right folder the moment they add it.</p>
        </div>
        {canEdit && <button className="primary" onClick={() => setCreating(true)}><Icon name="plus" size={16} /> New request</button>}
      </div>

      <ErrorNotice message={error} onRetry={() => { load(); }} />

      {!list ? <div aria-busy="true"><SkeletonStats count={4} /></div> : (
        <div className="stats">
          <Stat label="Waiting" value={open.length} note="Files not in yet" />
          <Stat label="Overdue" value={late.length} tone={late.length ? 'bad' : 'good'} note={late.length ? 'Past their due date: chase these first' : 'Nothing late'} />
          <Stat label="Asked of me" value={mine.length} tone={mine.length ? 'warn' : undefined} note={mine.length ? 'Waiting for your file' : 'Nothing asked of you'} />
          <Stat label="Received" value={received.length} tone="good" note="In the last 90 days" />
        </div>
      )}

      {list && (late.length > 0 || mine.length > 0) && (
        <section className={`card ${d.attention}`} aria-labelledby="req-attention">
          <h2 id="req-attention"><Icon name="warn" size={16} /> Needs attention</h2>
          <ul className={d.attentionList}>
            {mine.slice(0, 3).map((r) => <li key={`m${r.id}`}><span className={`${d.flag} ${d.flagWarn}`}>Asked of you</span><strong>{r.title}</strong><span className="muted">{r.due_date ? `due ${formatDate(r.due_date)}` : 'any time'}</span></li>)}
            {late.filter((r) => !r.mine).slice(0, 3).map((r) => <li key={`l${r.id}`}><span className={`${d.flag} ${d.flagBad}`}>Overdue</span><strong>{r.title}</strong><span className="muted">{r.assignee_email || 'someone'}, due {formatDate(r.due_date)}</span></li>)}
          </ul>
        </section>
      )}

      <div className={d.filterBar}>
        <Segmented<Show> label="Show requests" value={show} onChange={setShow}
          options={FILTERS.map((f) => ({ value: f.key, label: list ? `${f.label} ${countOf(f.key)}` : f.label }))} />
        <input type="search" aria-label="Search requests" placeholder="Search what, who or where" value={search} onChange={(e) => setSearch(e.target.value)} />
        {list && <span className={d.filterCount} role="status" aria-live="polite">{shown.length} of {list.length} shown</span>}
      </div>

      <input ref={fileInput} type="file" hidden aria-label="Choose the file to send" onChange={(e) => { answer(e.target.files?.[0]); e.target.value = ''; }} />

      {!list ? <div aria-busy="true"><SkeletonTable rows={4} columns={5} /></div> : list.length === 0 ? (
        <div className="card">
          <EmptyState icon="inbox" title="No file requests" line="Need a signed timesheet, an ID copy or a supplier certificate? Ask for it here and stop chasing by email."
            action={canEdit ? { label: 'New request', onClick: () => setCreating(true) } : undefined} />
        </div>
      ) : shown.length === 0 ? (
        <div className="card">
          <EmptyState compact tone={!q && (show === 'open' || show === 'mine' || show === 'late') ? 'done' : 'plain'} icon={q ? 'search' : 'inbox'}
            title={q ? 'Nothing matches' : show === 'mine' ? 'Nothing asked of you' : show === 'late' ? 'Nothing overdue' : show === 'open' ? 'Everything is in' : 'Nothing here'}
            line={q ? 'Try another word or filter.' : show === 'open' || show === 'mine' || show === 'late' ? 'Every requested file is in or still on time.' : 'Try another filter.'} action={{ label: 'Clear filters', onClick: clearFilters }} />
        </div>
      ) : (
        <div className="card table-wrap">
          <table>
            <caption className="sr-only">File requests</caption>
            <thead><tr><th scope="col">What’s needed</th><th scope="col" className={d.hideSm}>Asked of</th><th scope="col">Due</th><th scope="col" className={d.hideSm}>Status</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {shown.map((r) => {
                const overdue = r.status === 'open' && r.due_date && r.due_date < now;
                return (
                  <tr key={r.id}>
                    <td className="wrap">
                      <div className={d.nameStack}>
                        <strong>{r.title}</strong>
                        {r.note && <span className="muted">{r.note}</span>}
                        <span className={d.chips}>
                          <span className={d.chip}><DocsIcon name="folder" size={11} /> {r.workspace}</span>
                          <span className="muted" style={{ fontSize: 'var(--text-xs)' }}>Asked by {r.asked_by || 'someone'} · {ago(r.created_at)}</span>
                        </span>
                      </div>
                    </td>
                    <td className={d.hideSm}>{r.mine ? <strong>You</strong> : r.assignee_email || '—'}</td>
                    <td>{r.due_date ? <span className={overdue ? `${d.flag} ${d.flagBad}` : ''}>{overdue && <Icon name="warn" size={14} />}{formatDate(r.due_date)}{overdue ? ' · late' : ''}</span> : <span className="muted">Any time</span>}
                      <div className={d.showSm}><Pill map={REQUEST_STATUS} status={r.status} /></div></td>
                    <td className={d.hideSm}><Pill map={REQUEST_STATUS} status={r.status} /></td>
                    <td>
                      <div className="row-actions">
                        {r.status === 'open' && (r.mine || canEdit) && (
                          <button type="button" className="always" aria-label={`Add the file for ${r.title}`} aria-busy={busyId === r.id} disabled={busyId === r.id} onClick={() => pick(r)}>
                            <DocsIcon name="upload" size={14} /> {busyId === r.id ? 'Sending…' : 'Add file'}
                          </button>
                        )}
                        {r.status === 'done' && r.document_id && <Link className="button always" href={`/dashboard/docs?doc=${r.document_id}`}>View file</Link>}
                        {r.status === 'open' && canEdit && <button type="button" aria-label={`Cancel the request ${r.title}`} disabled={busyId === r.id} onClick={() => cancel(r)}>Cancel</button>}
                      </div>
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}

      {creating && <RequestForm onClose={() => setCreating(false)} onSaved={load} />}
    </div>
  );
}

function RequestForm({ onClose, onSaved }: { onClose: () => void; onSaved: () => void }) {
  const [members, setMembers] = useState<any[]>([]);
  const [workspaces, setWorkspaces] = useState<Workspace[]>([]);
  const [folders, setFolders] = useState<Folder[]>([]);
  const [form, setForm] = useState({ title: '', note: '', assignee: '', workspace_id: '', folder_id: '', due_date: inDays(7) });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string, value: string) => setForm((f) => ({ ...f, [key]: value }));

  useEffect(() => {
    rpc<any[]>('docs', 'members').then((list) => {
      setMembers(list);
      setForm((f) => ({ ...f, assignee: f.assignee || list.find((m) => !m.is_me)?.id || list[0]?.id || '' }));
    }).catch(() => setMembers([]));
    rpc<Workspace[]>('docs', 'workspaces_list').then((list) => {
      setWorkspaces(list);
      setForm((f) => ({ ...f, workspace_id: f.workspace_id || list[0]?.id || '' }));
    }).catch(() => setWorkspaces([]));
  }, []);

  useEffect(() => {
    if (form.workspace_id) loadFolders(form.workspace_id).then(setFolders).catch(() => setFolders([]));
  }, [form.workspace_id]);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('docs', 'request_create', { p_data: { ...form, folder_id: form.folder_id || null, due_date: form.due_date || null } });
        const who = members.find((m) => m.id === form.assignee);
        toast.success('Request created', { detail: `${who?.is_me ? 'You' : who?.email || 'They'} will see it under Asked of me` });
        onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title="New file request" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>What do you need?<input required autoFocus maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} placeholder="Signed delivery note for order 1042" /></label>
          <label>Ask
            <select required value={form.assignee} onChange={(e) => set('assignee', e.target.value)}>
              {members.map((m) => <option key={m.id} value={m.id}>{m.is_me ? `Me (${m.email})` : m.email}</option>)}
            </select>
          </label>
          <label>Due<input type="date" value={form.due_date} onChange={(e) => set('due_date', e.target.value)} /></label>
          <label>File it in
            <select required value={form.workspace_id} onChange={(e) => setForm((f) => ({ ...f, workspace_id: e.target.value, folder_id: '' }))}>
              {workspaces.map((w) => <option key={w.id} value={w.id}>{w.name}</option>)}
            </select>
          </label>
          <label>Folder
            <select value={form.folder_id} onChange={(e) => set('folder_id', e.target.value)}>
              <option value="">Top of the workspace</option>
              {folderOptions(folders).map((f) => <option key={f.id} value={f.id}>{f.label}</option>)}
            </select>
          </label>
          <label style={{ gridColumn: '1 / -1' }}>Note (optional)<textarea rows={2} maxLength={1000} value={form.note} onChange={(e) => set('note', e.target.value)} placeholder="A clear photo or scan is fine." /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy} className="primary">{busy ? 'Sending…' : 'Send request'}</button>

          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
