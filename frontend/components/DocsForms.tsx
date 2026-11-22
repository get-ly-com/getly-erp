import { DragEvent, FormEvent, useEffect, useRef, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { DocsIcon, EDIT_ROLES, ROLE_LABELS, formatBytes, select, uploadFile } from '@/components/DocsUi';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import d from '@/styles/docs.module.css';

export type Workspace = { id: string; name: string; kind: string; roles: string[]; documents: number };
export type Folder = { id: string; name: string; parent_id: string | null; workspace_id: string };

// Folder names with their path, for a picker: "Contracts / 2026"
export function folderOptions(folders: Folder[]) {
  const byId = new Map(folders.map((f) => [f.id, f]));
  const path = (f: Folder): string => {
    const parts = [f.name];
    let parent = f.parent_id ? byId.get(f.parent_id) : undefined;
    let guard = 0;
    while (parent && guard++ < 10) {
      parts.unshift(parent.name);
      parent = parent.parent_id ? byId.get(parent.parent_id) : undefined;
    }
    return parts.join(' / ');
  };
  return folders.map((f) => ({ id: f.id, label: path(f) })).sort((a, b) => a.label.localeCompare(b.label));
}

export const loadFolders = (workspace: string) =>
  select<Folder>('folders', 'id,name,parent_id,workspace_id', (q) => q.eq('workspace_id', workspace).is('deleted_at', null).order('name'));

// Tick boxes for "only these roles can see it". None ticked means everyone.
export function RoleChecks({ value, onChange, legend }: { value: string[]; onChange: (roles: string[]) => void; legend: string }) {
  return (
    <fieldset className={d.roleChecks}>
      <legend>{legend}</legend>
      {EDIT_ROLES.map((role) => (
        <label key={role} className={d.check}>
          <input type="checkbox" checked={value.includes(role)}
            onChange={(e) => onChange(e.target.checked ? [...value, role] : value.filter((r) => r !== role))} />
          {ROLE_LABELS[role]}
        </label>
      ))}
      <p className="muted">{value.length ? 'Owners always see it, plus the roles ticked.' : 'Nothing ticked: everyone in the company can see it.'}</p>
    </fieldset>
  );
}

// ---------- Upload ----------

type Pending = { file: File; state: 'waiting' | 'sending' | 'done' | 'failed'; error?: string };

export function UploadModal({ workspaces, workspaceId, folderId, onClose, onDone }: {
  workspaces: Workspace[]; workspaceId?: string; folderId?: string | null; onClose: () => void; onDone: () => void;
}) {
  const [workspace, setWorkspace] = useState(workspaceId || workspaces[0]?.id || '');
  const [folder, setFolder] = useState(folderId || '');
  const [folders, setFolders] = useState<Folder[]>([]);
  const [tags, setTags] = useState('');
  const [files, setFiles] = useState<Pending[]>([]);
  const [over, setOver] = useState(false);
  const [error, setError] = useState('');
  const input = useRef<HTMLInputElement>(null);
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (!workspace) return;
    loadFolders(workspace).then(setFolders).catch(() => setFolders([]));
  }, [workspace]);

  const add = (list: FileList | null) => {
    if (!list) return;
    setFiles((current) => [...current, ...Array.from(list).map((file) => ({ file, state: 'waiting' as const }))].slice(0, 25));
  };
  const onDrop = (event: DragEvent) => {
    event.preventDefault();
    setOver(false);
    add(event.dataTransfer.files);
  };

  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (!files.length) return setError('Choose at least one file');
    return run(async () => {
      setError('');
      const tagList = tags.split(',').map((t) => t.trim()).filter(Boolean);
      const list = files.map((item) => ({ ...item }));
      const show = () => setFiles(list.map((item) => ({ ...item })));
      let saved = 0;
      for (const item of list) {
        if (item.state === 'done') continue;
        item.state = 'sending';
        item.error = undefined;
        show();
        try {
          await uploadFile(item.file, { workspace_id: workspace, folder_id: folder || null, tags: tagList });
          saved++;
          item.state = 'done';
        } catch (err: any) {
          item.state = 'failed';
          item.error = err.message;
        }
        show();
      }
      if (saved) {
        toast.success(saved === 1 ? 'File added' : `${saved} files added`, { detail: `In ${workspaces.find((w) => w.id === workspace)?.name || 'Documents'}` });
        onDone();
      }
      if (list.every((item) => item.state === 'done')) onClose();
      else setError('Some files didn’t upload. Remove them or press Upload to try again.');
    });
  };

  return (
    <Modal title="Add files" onClose={busy ? undefined : onClose}>
      <form onSubmit={submit} className="stack">
        <div
          className={`${d.drop} ${over ? d.dropOver : ''}`}
          onDragOver={(e) => { e.preventDefault(); setOver(true); }}
          onDragLeave={() => setOver(false)}
          onDrop={onDrop}
        >
          <DocsIcon name="upload" size={24} />
          <strong>Drop files here</strong>
          <span className="muted">or</span>
          <button type="button" onClick={() => input.current?.click()}>Choose files</button>
          <input ref={input} type="file" multiple hidden aria-label="Choose files to upload" onChange={(e) => { add(e.target.files); e.target.value = ''; }} />
          <span className="muted">Up to 20 MB each. A file with the same name in the same folder becomes a new version.</span>
        </div>
        {files.length > 0 && (
          <ul className={d.uploadList}>
            {files.map((item, n) => (
              <li key={`${item.file.name}-${n}`}>
                <span className={d.uploadName}>{item.file.name}</span>
                <span className="muted">{formatBytes(item.file.size)}</span>
                {item.state === 'waiting' && !busy && (
                  <button type="button" className={d.iconButton} aria-label={`Remove ${item.file.name}`} onClick={() => setFiles(files.filter((_, i) => i !== n))}>×</button>
                )}
                {item.state === 'sending' && <span className="badge sent">Uploading</span>}
                {item.state === 'done' && <span className="badge done">Added</span>}
                {item.state === 'failed' && <span className="badge failed" title={item.error}>Failed</span>}
                {item.error && <span className="error" style={{ gridColumn: '1 / -1', margin: 0 }}>{item.error}</span>}
              </li>
            ))}
          </ul>
        )}
        <div className="form-grid">
          <label>Workspace
            <select value={workspace} onChange={(e) => { setWorkspace(e.target.value); setFolder(''); }}>
              {workspaces.map((w) => <option key={w.id} value={w.id}>{w.name}</option>)}
            </select>
          </label>
          <label>Folder
            <select value={folder} onChange={(e) => setFolder(e.target.value)}>
              <option value="">Top of the workspace</option>
              {folderOptions(folders).map((f) => <option key={f.id} value={f.id}>{f.label}</option>)}
            </select>
          </label>
          <label style={{ gridColumn: '1 / -1' }}>Tags (optional)
            <input value={tags} onChange={(e) => setTags(e.target.value)} placeholder="contract, 2026" maxLength={300} />
          </label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy || !files.length} aria-busy={busy} className="primary">{busy ? 'Uploading…' : files.length > 1 ? `Upload ${files.length} files` : 'Upload'}</button>
          <button type="button" disabled={busy} onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// ---------- Folder ----------

export function FolderForm({ workspaceId, parentId, folder, onClose, onSaved }: {
  workspaceId: string; parentId?: string | null; folder?: Folder; onClose: () => void; onSaved: (id: string) => void;
}) {
  const [name, setName] = useState(folder?.name || '');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        if (folder) {
          await rpc('docs', 'folder_rename', { p_folder: folder.id, p_name: name });
          toast.success('Folder renamed', { detail: name });
          onSaved(folder.id);
        } else {
          const id = await rpc<string>('docs', 'folder_create', { p_workspace: workspaceId, p_parent: parentId || null, p_name: name });
          toast.success('Folder created', { detail: name });
          onSaved(id);
        }
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={folder ? 'Rename folder' : 'New folder'} onClose={onClose}>
      <form onSubmit={submit}>
        <label>Folder name<input required autoFocus maxLength={120} value={name} onChange={(e) => setName(e.target.value)} placeholder="Supplier contracts" /></label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy} className="primary">{busy ? 'Saving…' : folder ? 'Save' : 'Create folder'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// ---------- Workspace ----------

export function WorkspaceForm({ workspace, onClose, onSaved }: { workspace?: Workspace; onClose: () => void; onSaved: (id: string) => void }) {
  const [name, setName] = useState(workspace?.name || '');
  const [roles, setRoles] = useState<string[]>(workspace?.roles || []);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const id = await rpc<string>('docs', 'workspace_save', { p_workspace: workspace?.id || null, p_data: { name, roles } });
        toast.success(workspace ? 'Workspace saved' : 'Workspace created', { detail: name });
        onSaved(id);
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={workspace ? 'Workspace settings' : 'New workspace'} onClose={onClose}>
      <form onSubmit={submit} className="stack">
        <label>Name<input required autoFocus maxLength={60} value={name} onChange={(e) => setName(e.target.value)} placeholder="Warehouse" /></label>
        <RoleChecks value={roles} onChange={setRoles} legend="Who can open it" />
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy} className="primary">{busy ? 'Saving…' : workspace ? 'Save' : 'Create workspace'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
