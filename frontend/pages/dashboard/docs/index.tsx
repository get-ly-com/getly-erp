import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useMemo, useRef, useState } from 'react';
import AppShell from '@/components/AppShell';
import DocsNav from '@/components/DocsNav';
import { Folder, FolderForm, RoleChecks, UploadModal, Workspace, WorkspaceForm, folderOptions, loadFolders } from '@/components/DocsForms';
import { DOC_COLUMNS, DocsIcon, FileBadge, ago, audience, formatBytes, openFile, select, uploadFile, useDocsAccess } from '@/components/DocsUi';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import d from '@/styles/docs.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Documents() {
  return <AppShell><DocumentsApp /></AppShell>;
}

type Doc = {
  id: string; name: string; workspace_id: string; folder_id: string | null; mime_type: string | null; size_bytes: number;
  version: number; storage_path: string; tags: string[]; roles: string[]; source: string; created_by: string;
  created_at: string; updated_at: string; deleted_at: string | null; text_read_at: string | null;
};

// Characters that mean something to the search filter are dropped
const clean = (text: string) => text.replace(/[,()*%\\{}"'.:]/g, ' ').replace(/\s+/g, ' ').trim();
const SOURCE: Record<string, string> = { upload: 'Uploaded', request: 'From a request', signed: 'Signed copy' };

function DocumentsApp() {
  const router = useRouter();
  const { canEdit, isManager } = useDocsAccess();
  const [workspaces, setWorkspaces] = useState<Workspace[] | null>(null);
  const [wsId, setWsId] = useState('');
  const [folders, setFolders] = useState<Folder[]>([]);
  const [folderId, setFolderId] = useState<string | null>(null);
  const [docs, setDocs] = useState<Doc[] | null>(null);
  const [view, setView] = useState<'files' | 'trash'>('files');
  const [search, setSearch] = useState('');
  const [found, setFound] = useState<Doc[] | null>(null);
  const [tick, setTick] = useState(0);
  const [counts, setCounts] = useState<{ requests: number | null; signing: number | null }>({ requests: null, signing: null });
  const [people, setPeople] = useState<Map<string, string>>(new Map());
  const [error, setError] = useState('');
  const [openId, setOpenId] = useState<string | null>(null);
  const [uploading, setUploading] = useState(false);
  const [folderForm, setFolderForm] = useState<{ folder?: Folder } | null>(null);
  const [wsForm, setWsForm] = useState<{ workspace?: Workspace } | null>(null);

  const workspace = workspaces?.find((w) => w.id === wsId);

  const loadWorkspaces = async () => {
    try {
      const list = await rpc<Workspace[]>('docs', 'workspaces_list');
      setWorkspaces(list);
      setWsId((current) => (current && list.some((w) => w.id === current) ? current : list[0]?.id || ''));
      setError('');
    } catch (err: any) {
      setError(err.message);
      setWorkspaces([]);
    }
  };

  const loadPlace = async (id = wsId) => {
    if (!id) return;
    try {
      const [folderRows, docRows] = await Promise.all([
        loadFolders(id),
        select<Doc>('documents', DOC_COLUMNS, (q) => {
          const base = q.eq('workspace_id', id);
          return (view === 'trash' ? base.not('deleted_at', 'is', null).order('deleted_at', { ascending: false }) : base.is('deleted_at', null).order('name')).limit(1000);
        })
      ]);
      setFolders(folderRows);
      setDocs(docRows);
    } catch (err: any) {
      setError(err.message);
      setDocs([]);
    }
  };

  const refresh = async () => {
    await Promise.all([loadPlace(), loadWorkspaces()]);
  };

  useEffect(() => {
    loadWorkspaces();
    rpc<any[]>('docs', 'members').then((list) => setPeople(new Map(list.map((m) => [m.id, m.is_me ? 'You' : m.email])))).catch(() => undefined);
    rpc<any[]>('docs', 'requests_list').then((list) => setCounts((c) => ({ ...c, requests: list.filter((r) => r.status === 'open').length }))).catch(() => undefined);
    rpc<any[]>('docs', 'sign_list').then((list) => setCounts((c) => ({ ...c, signing: list.filter((r) => r.status === 'sent').length }))).catch(() => undefined);
  }, []);

  useEffect(() => {
    setDocs(null);
    loadPlace();
  }, [wsId, view]);

  // A link to one file: /dashboard/docs?doc=<id>
  useEffect(() => {
    const id = typeof router.query.doc === 'string' ? router.query.doc : '';
    if (!id) return;
    select<Doc>('documents', DOC_COLUMNS, (q) => q.eq('id', id).limit(1)).then(([doc]) => {
      if (!doc) return toast.error('That file was not found');
      setWsId(doc.workspace_id);
      setFolderId(doc.folder_id);
      setOpenId(doc.id);
    }).catch(() => undefined);
  }, [router.query.doc]);

  // Search every workspace by name, tag or the text inside
  useEffect(() => {
    const words = clean(search);
    if (!words) return setFound(null);
    const timer = setTimeout(() => {
      select<Doc>('documents', DOC_COLUMNS, (q) => q.is('deleted_at', null)
        .or(`name.ilike.*${words}*,content_text.ilike.*${words}*,tags.cs.{${words.toLowerCase().split(/\s+/)[0]}}`)
        .order('updated_at', { ascending: false }).limit(50))
        .then(setFound).catch((err) => setError(err.message));
    }, 250);
    return () => clearTimeout(timer);
  }, [search, tick]);

  const byId = useMemo(() => new Map(folders.map((f) => [f.id, f])), [folders]);
  const trail = useMemo(() => {
    const out: Folder[] = [];
    let cursor = folderId ? byId.get(folderId) : undefined;
    let guard = 0;
    while (cursor && guard++ < 10) {
      out.unshift(cursor);
      cursor = cursor.parent_id ? byId.get(cursor.parent_id) : undefined;
    }
    return out;
  }, [folderId, byId]);

  const childFolders = folders.filter((f) => (f.parent_id || null) === folderId);
  const here = view === 'trash' ? docs || [] : (docs || []).filter((doc) => (doc.folder_id || null) === folderId);
  const wsName = (id: string) => workspaces?.find((w) => w.id === id)?.name || '';
  const totalFiles = (workspaces || []).reduce((sum, w) => sum + Number(w.documents || 0), 0);
  const all = docs || [];
  const recent = view === 'files' ? all.filter((doc) => Date.now() - new Date(doc.updated_at).getTime() < 7 * 86400000).length : 0;
  const openDoc = (found || []).concat(all).find((doc) => doc.id === openId) || null;

  const deleteFolder = async (folder: Folder) => {
    if (!(await confirmDialog(`Delete the folder “${folder.name}”? This can’t be undone.`))) return;
    try {
      await rpc('docs', 'folder_delete', { p_folder: folder.id });
      toast.success('Folder deleted', { detail: folder.name });
      loadPlace();
    } catch (err: any) {
      toast.error('Folder not deleted', { detail: err.message });
    }
  };

  const restore = async (doc: Doc) => {
    try {
      await rpc('docs', 'document_restore', { p_document: doc.id });
      toast.success('File restored', { detail: doc.name });
      refresh();
    } catch (err: any) {
      toast.error('Not restored', { detail: err.message });
    }
  };

  const shown = found ?? here;

  return (
    <div className={`stack ${d.page}`}>
      <DocsNav />
      <div className="page-head">
        <div>
          <h1>Documents</h1>
          <p className="muted">Every contract, invoice copy and policy in one place, filed by team and easy to find.</p>
        </div>
        {canEdit && workspaces && workspaces.length > 0 && (
          <div className={d.headActions}>
            <button onClick={() => setFolderForm({})} disabled={!wsId}><DocsIcon name="folder-plus" size={16} /> Folder</button>
            <button className="primary" onClick={() => setUploading(true)}><Icon name="plus" size={16} /> New file</button>
          </div>
        )}
      </div>

      <ErrorNotice message={error} onRetry={() => { loadWorkspaces(); }} />

      {!workspaces ? <div aria-busy="true"><SkeletonStats count={4} /></div> : (
        <div className="stats">
          <Stat label="Files" value={totalFiles} note={`Across ${workspaces.length} workspace${workspaces.length === 1 ? '' : 's'}`} />
          <Stat label="Changed this week" value={docs ? recent : '·'} note={`In ${workspace?.name || 'this workspace'}`} />
          <Stat label="Files asked for" value={counts.requests ?? '·'} tone={counts.requests ? 'warn' : undefined} note={counts.requests ? 'Requests still waiting: chase them' : 'Nothing waiting'} href="/dashboard/docs/requests" />
          <Stat label="Out for signing" value={counts.signing ?? '·'} tone={counts.signing ? 'warn' : undefined} note={counts.signing ? 'Not signed yet' : 'Nothing waiting'} href="/dashboard/docs/sign" />
        </div>
      )}

      {(counts.requests || counts.signing) ? (
        <section className={`card ${d.attention}`} aria-labelledby="docs-attention">
          <h2 id="docs-attention"><Icon name="warn" size={16} /> Waiting on someone</h2>
          <ul className={d.attentionList}>
            {counts.requests ? <li><span className={`${d.flag} ${d.flagWarn}`}>{counts.requests} file {counts.requests === 1 ? 'request' : 'requests'} open</span><Link href="/dashboard/docs/requests">See who still has to send them</Link></li> : null}
            {counts.signing ? <li><span className={`${d.flag} ${d.flagWarn}`}>{counts.signing} not signed yet</span><Link href="/dashboard/docs/sign">See who still has to sign</Link></li> : null}
          </ul>
        </section>
      ) : null}

      <div className={d.split}>
        <aside className={d.rail} aria-label="Workspaces">
          <div className={d.railHead}>
            <span>Workspaces</span>
            {isManager && <button type="button" className={d.iconButton} aria-label="New workspace" title="New workspace" onClick={() => setWsForm({})}><Icon name="plus" size={15} /></button>}
          </div>
          {!workspaces ? <SkeletonTable rows={4} columns={1} /> : workspaces.map((w) => (
            <button key={w.id} type="button" aria-pressed={w.id === wsId} className={d.railItem}
              onClick={() => { setWsId(w.id); setFolderId(null); setSearch(''); }}>
              <DocsIcon name={w.roles.length ? 'lock' : 'layers'} size={16} />
              <span className={d.railName}>{w.name}</span>
              <span className={d.railCount}>{w.documents}</span>
            </button>
          ))}
        </aside>

        <section className={d.main}>
          <div className={d.placeHead}>
            <nav className={d.crumbs} aria-label="Folder path">
              <button type="button" onClick={() => setFolderId(null)}>{workspace?.name || 'Documents'}</button>
              {view === 'files' && trail.map((f) => (
                <span key={f.id} className={d.crumbPart}>
                  <Icon name="chevron-right" size={12} />
                  <button type="button" onClick={() => setFolderId(f.id)} aria-current={f.id === folderId ? 'page' : undefined}>{f.name}</button>
                </span>
              ))}
              {view === 'trash' && <span className={d.crumbPart}><Icon name="chevron-right" size={12} /><span>Trash</span></span>}
            </nav>
            {workspace && (
              <span className={d.audience} title="Who can open this workspace">
                <DocsIcon name={workspace.roles.length ? 'lock' : 'layers'} size={13} /> {audience(workspace.roles)}
                {isManager && <button type="button" className={d.linkButton} onClick={() => setWsForm({ workspace })}>Change</button>}
              </span>
            )}
          </div>

          <div className={d.toolbar}>
            <input type="search" aria-label="Search all files" placeholder="Search every file by name, tag or text" value={search} onChange={(e) => setSearch(e.target.value)} />
            <Segmented<'files' | 'trash'> label="Show" value={view} onChange={(v) => { setView(v); if (v === 'trash') setSearch(''); }}
              options={[
                { value: 'files', label: `Files ${workspace ? workspace.documents : ''}`.trim() },
                { value: 'trash', label: view === 'trash' && docs ? `Trash ${docs.length}` : 'Trash' }
              ]} />
          </div>

          {!docs && !found ? <div aria-busy="true"><SkeletonTable rows={5} columns={4} /></div> : (
            <>
              <p className={found ? 'muted' : 'sr-only'} style={{ margin: 0 }} role="status" aria-live="polite">{found && <>{found.length} result{found.length === 1 ? '' : 's'} for “{search.trim()}” in all workspaces</>}</p>
              {!found && view === 'files' && childFolders.length === 0 && here.length === 0 ? (
                <div className="card">
                  <EmptyState icon="inbox" title={folderId ? 'This folder is empty' : `Nothing in ${workspace?.name || 'this workspace'} yet`}
                    line="Drop in contracts, price lists or policies. Anyone with access can find them in seconds."
                    action={canEdit ? { label: 'Add files', onClick: () => setUploading(true) } : undefined}
                    secondary={canEdit ? { label: 'New folder', onClick: () => setFolderForm({}) } : undefined} />
                </div>
              ) : !found && view === 'trash' && here.length === 0 ? (
                <div className="card"><EmptyState tone="done" icon="paid" title="Trash is empty" line="Files you move to Trash wait here, so they can be brought back." action={{ label: 'Back to files', onClick: () => setView('files') }} /></div>
              ) : found && found.length === 0 ? (
                <div className="card"><EmptyState compact icon="search" title="Nothing matches" line="Try another word, or part of the file name." action={{ label: 'Clear search', onClick: () => setSearch('') }} /></div>
              ) : (
                <div className="card table-wrap">
                  <table className={d.fileTable}>
                    <thead>
                      <tr><th>Name</th><th className={d.hideSm}>{found ? 'Workspace' : 'Owner'}</th><th>{view === 'trash' ? 'Moved to Trash' : 'Updated'}</th><th className={d.hideSm}>Size</th><th aria-label="Actions" /></tr>
                    </thead>
                    <tbody>
                      {!found && view === 'files' && childFolders.map((f) => (
                        <tr key={f.id} className={d.clickRow} onClick={(e) => { if (!(e.target as HTMLElement).closest('button')) setFolderId(f.id); }}>
                          <td className="wrap">
                            <div className={d.nameCell}>
                              <FileBadge name={f.name} folder />
                              <button type="button" className={d.nameButton} onClick={() => setFolderId(f.id)}>{f.name}</button>
                            </div>
                          </td>
                          <td className={d.hideSm}><span className="muted">Folder</span></td>
                          <td><span className="muted">{(docs || []).filter((doc) => doc.folder_id === f.id).length} files</span></td>
                          <td className={d.hideSm} />
                          <td>
                            {canEdit && (
                              <div className="row-actions">
                                <button type="button" aria-label={`Rename folder ${f.name}`} onClick={() => setFolderForm({ folder: f })}>Rename</button>
                                <button type="button" className="danger" aria-label={`Delete folder ${f.name}`} onClick={() => deleteFolder(f)}>Delete</button>
                              </div>
                            )}
                          </td>
                        </tr>
                      ))}
                      {shown.map((doc) => (
                        <tr key={doc.id} className={d.clickRow} onClick={(e) => { if (!(e.target as HTMLElement).closest('button')) setOpenId(doc.id); }}>
                          <td className="wrap">
                            <div className={d.nameCell}>
                              <FileBadge name={doc.name} mime={doc.mime_type} />
                              <div className={d.nameStack}>
                                <button type="button" className={d.nameButton} onClick={() => setOpenId(doc.id)}>{doc.name}</button>
                                {(doc.tags.length > 0 || doc.version > 1 || doc.roles.length > 0) && (
                                  <span className={d.chips}>
                                    {doc.version > 1 && <span className={d.chip}>v{doc.version}</span>}
                                    {doc.roles.length > 0 && <span className={d.chip} title={audience(doc.roles)}><DocsIcon name="lock" size={11} /> Limited</span>}
                                    {doc.tags.slice(0, 3).map((tag) => <span key={tag} className={d.chip}>#{tag}</span>)}
                                  </span>
                                )}
                              </div>
                            </div>
                          </td>
                          <td className={d.hideSm}>{found ? wsName(doc.workspace_id) : people.get(doc.created_by) || <span className="muted">—</span>}</td>
                          <td><span title={formatDate(view === 'trash' ? doc.deleted_at : doc.updated_at)}>{ago(view === 'trash' ? doc.deleted_at : doc.updated_at)}</span></td>
                          <td className={`${d.hideSm} num`}>{formatBytes(doc.size_bytes)}</td>
                          <td>
                            <div className="row-actions">
                              {view === 'trash' ? (
                                canEdit && <button type="button" aria-label={`Restore ${doc.name}`} onClick={() => restore(doc)}>Restore</button>
                              ) : (
                                <button type="button" className="always" aria-label={`Open ${doc.name}`} onClick={() => openFile(doc.storage_path).catch((err) => toast.error(err.message))}>Open</button>
                              )}
                            </div>
                          </td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
            </>
          )}
        </section>
      </div>

      <DocDrawer doc={openDoc} workspaces={workspaces || []} people={people} canEdit={canEdit} isManager={isManager}
        onClose={() => {
          setOpenId(null);
          if (router.query.doc) router.replace('/dashboard/docs', undefined, { shallow: true });
        }}
        onChanged={async () => {
          await refresh();
          setTick((n) => n + 1);
        }} />

      {uploading && workspaces && (
        <UploadModal workspaces={workspaces} workspaceId={wsId} folderId={folderId} onClose={() => setUploading(false)} onDone={refresh} />
      )}
      {folderForm && wsId && (
        <FolderForm workspaceId={wsId} parentId={folderId} folder={folderForm.folder} onClose={() => setFolderForm(null)} onSaved={() => loadPlace()} />
      )}
      {wsForm && (
        <WorkspaceForm workspace={wsForm.workspace} onClose={() => setWsForm(null)}
          onSaved={async (id) => { await loadWorkspaces(); setWsId(id); setFolderId(null); }} />
      )}
    </div>
  );
}

// ---------- One file ----------

function DocDrawer({ doc, workspaces, people, canEdit, isManager, onClose, onChanged }: {
  doc: Doc | null; workspaces: Workspace[]; people: Map<string, string>; canEdit: boolean; isManager: boolean;
  onClose: () => void; onChanged: () => Promise<void> | void;
}) {
  const [versions, setVersions] = useState<any[] | null>(null);
  const [links, setLinks] = useState<any[]>([]);
  const [editing, setEditing] = useState(false);
  const [form, setForm] = useState({ name: '', tags: '', roles: [] as string[], workspace_id: '', folder_id: '' });
  const [folders, setFolders] = useState<Folder[]>([]);
  const [error, setError] = useState('');
  const versionInput = useRef<HTMLInputElement>(null);
  const { busy, run } = useSubmit();

  const loadExtras = (id: string) => {
    select('versions', 'id,version,name,size_bytes,note,uploaded_by,created_at,storage_path', (q) => q.eq('document_id', id).order('version', { ascending: false }))
      .then(setVersions).catch(() => setVersions([]));
    select('links', 'id,record_type,record_id,created_at', (q) => q.eq('document_id', id).order('created_at')).then(setLinks).catch(() => setLinks([]));
  };

  useEffect(() => {
    setEditing(false);
    setError('');
    setVersions(null);
    if (doc) loadExtras(doc.id);
  }, [doc?.id, doc?.version]);

  useEffect(() => {
    if (editing && form.workspace_id) loadFolders(form.workspace_id).then(setFolders).catch(() => setFolders([]));
  }, [editing, form.workspace_id]);

  if (!doc) return <Drawer open={false} title="" onClose={onClose}>{null}</Drawer>;
  const trashed = !!doc.deleted_at;

  const startEdit = () => {
    setForm({ name: doc.name, tags: doc.tags.join(', '), roles: doc.roles, workspace_id: doc.workspace_id, folder_id: doc.folder_id || '' });
    setEditing(true);
  };

  const save = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const data: any = { name: form.name, tags: form.tags.split(',').map((t) => t.trim()).filter(Boolean) };
        if (isManager) data.roles = form.roles;
        if (form.workspace_id !== doc.workspace_id) data.workspace_id = form.workspace_id;
        data.folder_id = form.folder_id || null;
        await rpc('docs', 'document_update', { p_document: doc.id, p_data: data });
        toast.success('File saved', { detail: form.name });
        setEditing(false);
        await onChanged();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const trash = () => run(async () => {
    try {
      await rpc('docs', 'document_trash', { p_document: doc.id });
      toast.info('Moved to Trash', {
        detail: doc.name,
        action: { label: 'Undo', onClick: () => rpc('docs', 'document_restore', { p_document: doc.id }).then(() => onChanged()).catch((err) => toast.error(err.message)) }
      });
      onClose();
      await onChanged();
    } catch (err: any) {
      toast.error('Not moved', { detail: err.message });
    }
  });

  const restore = () => run(async () => {
    try {
      await rpc('docs', 'document_restore', { p_document: doc.id });
      toast.success('File restored', { detail: doc.name });
      onClose();
      await onChanged();
    } catch (err: any) {
      toast.error('Not restored', { detail: err.message });
    }
  });

  const newVersion = (file?: File) => {
    if (!file) return;
    return run(async () => {
      try {
        const saved = await uploadFile(file, { document_id: doc.id, workspace_id: doc.workspace_id, folder_id: doc.folder_id, name: doc.name });
        toast.success('New version added', { detail: `${doc.name} is now version ${saved.version}` });
        await onChanged();
      } catch (err: any) {
        toast.error('Version not added', { detail: err.message });
      }
    });
  };

  const unlink = async (link: any) => {
    if (!(await confirmDialog(`Remove the link to this ${link.record_type}? The file itself stays.`))) return;
    try {
      await rpc('docs', 'link_remove', { p_link: link.id });
      setLinks(links.filter((l) => l.id !== link.id));
      toast.success('Link removed');
    } catch (err: any) {
      toast.error('Link not removed', { detail: err.message });
    }
  };

  const ws = workspaces.find((w) => w.id === doc.workspace_id);

  return (
    <Drawer open={!!doc} title={doc.name} subtitle={`${ws?.name || ''} · version ${doc.version}`} onClose={onClose}
      footer={!editing && (
        <div className={`${d.drawerFoot} ${d.page}`}>
          {!trashed && <button className="primary" onClick={() => openFile(doc.storage_path).catch((err) => toast.error(err.message))}><Icon name="external" size={15} /> Open</button>}
          {!trashed && <button onClick={() => openFile(doc.storage_path, doc.name, true).catch((err) => toast.error(err.message))}><DocsIcon name="download" size={15} /> Download</button>}
          {canEdit && trashed && <button className="primary" disabled={busy} onClick={restore}><DocsIcon name="restore" size={15} /> Restore</button>}
          {canEdit && !trashed && <button className="danger" disabled={busy} onClick={trash}><DocsIcon name="trash" size={15} /> Trash</button>}
        </div>
      )}>
      <div className={`stack ${d.page}`}>
        <div className={d.preview}>
          <FileBadge name={doc.name} mime={doc.mime_type} />
          <div>
            <strong>{doc.mime_type || 'File'}</strong>
            <span className="muted"> · {formatBytes(doc.size_bytes)}</span>
          </div>
        </div>

        {editing ? (
          <form onSubmit={save} className="stack">
            <label>Name<input required maxLength={200} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
            <div className="form-grid">
              <label>Workspace
                <select value={form.workspace_id} onChange={(e) => setForm({ ...form, workspace_id: e.target.value, folder_id: '' })}>
                  {workspaces.map((w) => <option key={w.id} value={w.id}>{w.name}</option>)}
                </select>
              </label>
              <label>Folder
                <select value={form.folder_id} onChange={(e) => setForm({ ...form, folder_id: e.target.value })}>
                  <option value="">Top of the workspace</option>
                  {folderOptions(folders).map((f) => <option key={f.id} value={f.id}>{f.label}</option>)}
                </select>
              </label>
            </div>
            <label>Tags<input value={form.tags} onChange={(e) => setForm({ ...form, tags: e.target.value })} placeholder="contract, supplier" /></label>
            {isManager && <RoleChecks value={form.roles} onChange={(roles) => setForm({ ...form, roles })} legend="Who can see this file" />}
            <ErrorNotice message={error} />
            <div className="form-actions">
              <button disabled={busy} aria-busy={busy} className="primary">{busy ? 'Saving…' : 'Save'}</button>
              <button type="button" onClick={() => setEditing(false)}>Cancel</button>
            </div>
          </form>
        ) : (
          <>
            <dl className={d.facts}>
              <dt>Where</dt><dd>{ws?.name}{doc.folder_id ? ' · in a folder' : ''}</dd>
              <dt>Who can see it</dt><dd>{doc.roles.length ? audience(doc.roles) : audience(ws?.roles)}</dd>
              <dt>Added by</dt><dd>{people.get(doc.created_by) || '—'} · {formatDate(doc.created_at)}</dd>
              <dt>Last change</dt><dd>{ago(doc.updated_at)}</dd>
              <dt>How it came in</dt><dd>{SOURCE[doc.source] || doc.source}</dd>
              <dt>Tags</dt><dd>{doc.tags.length ? <span className={d.chips}>{doc.tags.map((t) => <span key={t} className={d.chip}>#{t}</span>)}</span> : <span className="muted">None</span>}</dd>
            </dl>
            {canEdit && !trashed && (
              <div className={d.inlineActions}>
                <button type="button" onClick={startEdit}><DocsIcon name="pen" size={15} /> Edit details or move</button>
                <button type="button" disabled={busy} onClick={() => versionInput.current?.click()}><DocsIcon name="upload" size={15} /> Upload new version</button>
                <input ref={versionInput} type="file" hidden aria-label="Choose the new version" onChange={(e) => { newVersion(e.target.files?.[0]); e.target.value = ''; }} />
              </div>
            )}
          </>
        )}

        <div className={d.section}>
          <h3><DocsIcon name="history" size={16} /> Versions</h3>
          {!versions ? <SkeletonTable rows={2} columns={3} /> : versions.length === 0 ? <p className="muted">No earlier versions.</p> : (
            <ul className={d.versionList}>
              {versions.map((v) => (
                <li key={v.id}>
                  <span className={d.versionNo}>v{v.version}</span>
                  <div className={d.nameStack}>
                    <span>{v.note || (v.version === 1 ? 'First upload' : 'New version')}</span>
                    <span className="muted">{people.get(v.uploaded_by) || 'Someone'} · {ago(v.created_at)} · {formatBytes(v.size_bytes)}</span>
                  </div>
                  <button type="button" className="always" aria-label={`Download version ${v.version}`} onClick={() => openFile(v.storage_path, v.name, true).catch((err) => toast.error(err.message))}><DocsIcon name="download" size={15} /></button>
                </li>
              ))}
            </ul>
          )}
        </div>

        {links.length > 0 && (
          <div className={d.section}>
            <h3><DocsIcon name="link" size={16} /> Linked to</h3>
            <ul className={d.versionList}>
              {links.map((link) => (
                <li key={link.id}>
                  <span className={d.chip} style={{ textTransform: 'capitalize' }}>{link.record_type}</span>
                  <span className="muted">Added {formatDate(link.created_at)}</span>
                  {canEdit && <button type="button" aria-label={`Remove link to ${link.record_type}`} onClick={() => unlink(link)}>Remove</button>}

                </li>
              ))}
            </ul>
          </div>
        )}
      </div>
    </Drawer>
  );
}
