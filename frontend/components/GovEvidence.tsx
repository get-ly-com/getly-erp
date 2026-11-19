import { FormEvent, useEffect, useState } from 'react';
import { uploadFile } from '@/components/DocsUi';
import { Tabs, todayIso } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

// Add a file (kept in Documents, with versions), a link or a note as evidence.
// Files go into a Documents workspace the person can open, so they stay searchable and versioned.

export type EvidencePayload = { kind: 'file' | 'link' | 'note'; title: string; url?: string; document_id?: string; note: string; collected_on?: string; review_by?: string };
type Kind = 'file' | 'link' | 'note';

export default function EvidenceForm({ title, kinds = ['file', 'link', 'note'], dates = true, defaultReview, onSubmit, onClose }: {
  title: string; kinds?: Kind[]; dates?: boolean; defaultReview?: string;
  onSubmit: (payload: EvidencePayload) => Promise<void>; onClose: () => void;
}) {
  const [kind, setKind] = useState<Kind>(kinds[0]);
  const [name, setName] = useState('');
  const [url, setUrl] = useState('');
  const [note, setNote] = useState('');
  const [file, setFile] = useState<File | null>(null);
  const [workspaces, setWorkspaces] = useState<{ id: string; name: string }[]>([]);
  const [workspace, setWorkspace] = useState('');
  const [collected, setCollected] = useState(todayIso());
  const [review, setReview] = useState(defaultReview || '');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (!kinds.includes('file')) return;
    rpc<{ id: string; name: string }[]>('docs', 'workspaces_list').then((list) => {
      setWorkspaces(list || []);
      setWorkspace((list || []).find((w) => /general|compliance|finance/i.test(w.name))?.id || list?.[0]?.id || '');
    }).catch(() => setWorkspaces([]));
  }, []);

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        let documentId: string | undefined;
        if (kind === 'file') {
          if (!file) throw new Error('Choose a file to upload');
          if (!workspace) throw new Error('Choose where in Documents to keep it');
          const doc = await uploadFile(file, { workspace_id: workspace, tags: ['evidence'] });
          documentId = doc?.id;
        }
        await onSubmit({
          kind, title: name.trim() || (kind === 'file' && file ? file.name : ''), note,
          url: kind === 'link' ? url.trim() : undefined, document_id: documentId,
          collected_on: dates ? collected : undefined, review_by: dates && review ? review : undefined
        });
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={title} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        {kinds.length > 1 && <Tabs<Kind> value={kind} onChange={setKind} options={kinds.map((k) => ({ id: k, label: k === 'file' ? 'Upload a file' : k === 'link' ? 'Link' : 'Note' }))} />}
        {kind === 'file' && (
          <>
            <label>File<input type="file" onChange={(e) => setFile(e.target.files?.[0] || null)} /></label>
            <label>Keep it in Documents, in
              <select value={workspace} onChange={(e) => setWorkspace(e.target.value)}>
                {workspaces.length === 0 && <option value="">No workspace you can add to</option>}
                {workspaces.map((w) => <option key={w.id} value={w.id}>{w.name}</option>)}
              </select>
            </label>
          </>
        )}
        {kind === 'link' && <label>Link<input type="url" required placeholder="https://" value={url} onChange={(e) => setUrl(e.target.value)} /></label>}
        <label>Name<input maxLength={200} value={name} onChange={(e) => setName(e.target.value)} placeholder={kind === 'file' ? 'Uses the file name if left empty' : 'For example: Q3 access review sign-off'} required={kind !== 'file'} /></label>
        <label>{kind === 'note' ? 'What was checked, and what you found' : 'Notes'}<textarea maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)} required={kind === 'note'} /></label>
        {dates && (
          <div className="form-grid">
            <label>Collected on<input type="date" max={todayIso()} value={collected} onChange={(e) => setCollected(e.target.value)} /></label>
            <label>Review by<input type="date" value={review} onChange={(e) => setReview(e.target.value)} /><span className="muted small">Left empty, it follows how often the control is tested.</span></label>
          </div>
        )}
        {error && <p className="error">{error}</p>}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Add'}</button></div>
      </form>
    </Modal>
  );
}
