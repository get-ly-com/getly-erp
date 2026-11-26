import { FormEvent, useEffect, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { today } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';

// Submittal and drawing files live in the private project-files bucket, in <tenant>/<project>/<file>,
// the same folder rule as the site diary photos (migration 899).
export const PROJECT_FILES = 'project-files';
const ACCEPT = '.pdf,.jpg,.jpeg,.png,.webp,.dwg,.dxf,.doc,.docx,.xls,.xlsx,.zip';
const MIME: Record<string, string> = {
  pdf: 'application/pdf', jpg: 'image/jpeg', jpeg: 'image/jpeg', png: 'image/png', webp: 'image/webp', dwg: 'image/vnd.dwg', dxf: 'image/vnd.dxf',
  doc: 'application/msword', docx: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document', xls: 'application/vnd.ms-excel',
  xlsx: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet', zip: 'application/zip'
};

export const fileName = (path: string) => (path.split('/').pop() || path).replace(/^\d+-[a-z0-9]{6}-/, '');

export async function uploadProjectFile(projectId: string, file: File) {
  const tenant = await currentTenantId();
  const ext = (file.name.split('.').pop() || '').toLowerCase().replace(/[^a-z0-9]/g, '');
  if (!MIME[ext]) throw new Error('Use PDF, an image, DWG, DXF, Word, Excel or ZIP files');
  const safe = file.name.replace(/\.[^.]+$/, '').replace(/[^A-Za-z0-9._-]+/g, '-').slice(0, 80) || 'file';
  const path = `${tenant}/${projectId}/${Date.now()}-${Math.random().toString(36).slice(2, 8)}-${safe}.${ext}`;
  const { error } = await getSupabase().storage.from(PROJECT_FILES).upload(path, file, { contentType: file.type || MIME[ext], upsert: false });
  if (error) throw new Error(error.message.includes('row-level') ? 'You can’t add files to this project' : 'A file didn’t upload. Keep each file under 25 MB.');
  return path;
}

export async function removeProjectFiles(paths: string[]) {
  const list = paths.filter(Boolean);
  if (list.length) await getSupabase().storage.from(PROJECT_FILES).remove(list);
}

export function useFileUrls(paths: string[]) {
  const [urls, setUrls] = useState<Record<string, string>>({});
  const key = paths.join('|');
  useEffect(() => {
    if (!paths.length) return;
    getSupabase().storage.from(PROJECT_FILES).createSignedUrls(paths, 3600).then(({ data: signed }) => {
      const out: Record<string, string> = {};
      for (const row of signed || []) if (row.path && row.signedUrl) out[row.path] = row.signedUrl;
      setUrls(out);
    });
  }, [key]);
  return urls;
}

export function FileLinks({ paths, urls }: { paths: string[]; urls: Record<string, string> }) {
  if (!paths?.length) return null;
  return (
    <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap', marginTop: 4 }}>
      {paths.map((path) => urls[path]
        ? <a key={path} className="badge" href={urls[path]} target="_blank" rel="noreferrer">{fileName(path)}</a>
        : <span key={path} className="badge">{fileName(path)}</span>)}
    </div>
  );
}

export function FilePicker({ projectId, files, setFiles, max = 20, label = 'Files' }: {
  projectId: string; files: string[]; setFiles: (f: string[]) => void; max?: number; label?: string;
}) {
  const [uploading, setUploading] = useState(false);
  const add = async (list: FileList | null) => {
    if (!list?.length || !projectId) return;
    setUploading(true);
    try {
      const added: string[] = [];
      for (const file of Array.from(list).slice(0, max - files.length)) added.push(await uploadProjectFile(projectId, file));
      setFiles([...files, ...added]);
    } catch (err: any) { toast.error(err.message); } finally { setUploading(false); }
  };
  return (
    <>
      <label>{label}<input type="file" accept={ACCEPT} multiple={max > 1} disabled={!projectId || uploading || files.length >= max} onChange={(e) => add(e.target.files)} /></label>
      {uploading && <p className="muted small">Uploading</p>}
      {files.length > 0 && (
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
          {files.map((path) => <button type="button" key={path} className="badge" onClick={() => setFiles(files.filter((p) => p !== path))}>{fileName(path)} ×</button>)}
        </div>
      )}
    </>
  );
}

export const TRANSMITTAL_PURPOSES: Record<string, string> = {
  for_information: 'For information', for_review: 'For review', for_approval: 'For approval', for_construction: 'For construction',
  for_tender: 'For tender', returned_reviewed: 'Returned after review', as_requested: 'As requested'
};
export const TRANSMITTAL_METHODS: Record<string, string> = { email: 'Email', hand: 'By hand', post: 'Post', courier: 'Courier', portal: 'Portal' };
export const trCode = (n: number) => `TR-${String(n).padStart(3, '0')}`;

type Recipient = { name: string; company: string; email: string; user_id: string };
const blank = (): Recipient => ({ name: '', company: '', email: '', user_id: '' });

// Records an issued transmittal for drawing revisions and/or submittals on one project.
export function TransmittalModal({ projectId, items, people, defaultPurpose = 'for_information', defaultSubject = '', onClose, onSaved }: {
  projectId: string;
  items: { drawing_revision_ids?: string[]; submittal_ids?: string[]; labels: string[] };
  people: any[];
  defaultPurpose?: string;
  defaultSubject?: string;
  onClose: () => void;
  onSaved: () => Promise<void> | void;
}) {
  const [form, setForm] = useState({ subject: defaultSubject, purpose: defaultPurpose, method: 'email', sent_on: today(), copies: '1', note: '' });
  const [recipients, setRecipients] = useState<Recipient[]>([blank()]);
  const { busy, run } = useSubmit();
  const set = (key: string) => (e: any) => setForm({ ...form, [key]: e.target.value });
  const setR = (i: number, key: keyof Recipient) => (e: any) => setRecipients(recipients.map((r, at) => at === i ? { ...r, [key]: e.target.value } : r));
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const res: any = await rpc('projects', 'save_transmittal', {
          p_project: projectId,
          p_data: { ...form, copies: Number(form.copies) || 1, recipients, drawing_revision_ids: items.drawing_revision_ids || [], submittal_ids: items.submittal_ids || [] }
        });
        toast.success(`${res.code} recorded`);
        await onSaved();
        onClose();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title="Record a transmittal" onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <div className="small">
          <b>Sending {items.labels.length} item{items.labels.length === 1 ? '' : 's'}</b>
          <ul style={{ margin: '4px 0 0', paddingLeft: 18 }}>{items.labels.slice(0, 12).map((l) => <li key={l}>{l}</li>)}</ul>
          {items.labels.length > 12 && <span className="muted">and {items.labels.length - 12} more</span>}
        </div>
        <label>Subject<input value={form.subject} onChange={set('subject')} required maxLength={200} placeholder="Construction issue, ground floor" /></label>
        <div className="form-grid">
          <label>Sent for<select value={form.purpose} onChange={set('purpose')}>
            {Object.entries(TRANSMITTAL_PURPOSES).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
          </select></label>
          <label>Sent by<select value={form.method} onChange={set('method')}>
            {Object.entries(TRANSMITTAL_METHODS).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
          </select></label>
          <label>Date sent<input type="date" value={form.sent_on} onChange={set('sent_on')} required /></label>
          <label>Copies each<input type="number" min={1} max={100} value={form.copies} onChange={set('copies')} /></label>
        </div>
        <fieldset className="stack" style={{ border: 0, padding: 0, margin: 0 }}>
          <legend><b>Recipients</b></legend>
          {recipients.map((r, i) => (
            <div key={i} className="form-grid">
              <label>Team member<select value={r.user_id} onChange={setR(i, 'user_id')}>
                <option value="">Someone outside the team</option>
                {people.map((p) => <option key={p.user_id} value={p.user_id}>{p.name || p.email}</option>)}
              </select></label>
              {!r.user_id && <label>Name<input value={r.name} onChange={setR(i, 'name')} maxLength={200} placeholder="Site manager" /></label>}
              <label>Company<input value={r.company} onChange={setR(i, 'company')} maxLength={200} /></label>
              {!r.user_id && <label>Email<input type="email" value={r.email} onChange={setR(i, 'email')} maxLength={200} /></label>}
              {recipients.length > 1 && <button type="button" onClick={() => setRecipients(recipients.filter((_, at) => at !== i))} style={{ alignSelf: 'end' }}>Remove</button>}
            </div>
          ))}
          {recipients.length < 50 && <button type="button" onClick={() => setRecipients([...recipients, blank()])} style={{ alignSelf: 'flex-start' }}>Add recipient</button>}
        </fieldset>
        <label>Note<textarea rows={2} value={form.note} onChange={set('note')} maxLength={2000} /></label>
        <p className="muted small">This records what was sent and to whom. Team members get a bell; send the files to outside recipients the usual way.</p>
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>Record transmittal</button>
        </div>
      </form>
    </Modal>
  );
}
