import { ChangeEvent, useCallback, useEffect, useRef, useState } from 'react';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';
import { safeFileName } from '@/lib/people';
import { getSupabase } from '@/lib/supabase';
import RecordComments, { COMMENT_RECORD_TYPES, CommentRecordType } from '@/components/RecordComments';
import { confirmDialog } from '@/components/ConfirmDialog';

// Files attached to a core record (customer, vendor, deal, quote, purchase order, inventory item, bill, invoice).
// Files sit in the private record-files bucket at <tenant>/<record type>/<record id>/<uuid>-<file name>.
// You see them if you can see the record; anyone who can edit the record can add them. Migrations 883 and 901.
export type AttachmentRecordType = 'customer' | 'vendor' | 'deal' | 'quote' | 'purchase_order' | 'item' | 'bill' | 'invoice';

const BUCKET = 'record-files';
const MAX_BYTES = 10 * 1024 * 1024;
const FILE_TYPES: Record<string, string> = {
  pdf: 'application/pdf', jpg: 'image/jpeg', jpeg: 'image/jpeg', png: 'image/png', webp: 'image/webp', gif: 'image/gif',
  heic: 'image/heic', txt: 'text/plain', csv: 'text/csv',
  doc: 'application/msword', docx: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  xls: 'application/vnd.ms-excel', xlsx: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  ppt: 'application/vnd.ms-powerpoint', pptx: 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
};
// Types a browser can show in a tab; the rest download
const PREVIEWABLE = new Set(['application/pdf', 'image/jpeg', 'image/png', 'image/webp', 'image/gif', 'text/plain']);

const extensionOf = (name: string) => (name.includes('.') ? name.split('.').pop()!.toLowerCase() : '');
const sizeText = (bytes: number) => (bytes >= 1024 * 1024 ? `${(bytes / (1024 * 1024)).toFixed(1)} MB` : `${Math.max(1, Math.round(bytes / 1024))} KB`);

type FileRow = {
  id: string; file_name: string; storage_path: string; size_bytes: number; mime_type: string;
  uploader: string | null; created_at: string; can_delete: boolean;
};

// Invoices, bills, purchase orders and items also show their comments under the files (migration 917).
// Pass comments={false} to show files only.
export default function Attachments({ recordType, recordId, title = 'Files', comments = true }: { recordType: AttachmentRecordType; recordId: string; title?: string; comments?: boolean }) {
  const [files, setFiles] = useState<FileRow[]>([]);
  const [canAdd, setCanAdd] = useState(false);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const input = useRef<HTMLInputElement>(null);

  const load = useCallback(async () => {
    if (!recordId) return;
    try {
      const result = await rpc('core', 'attachments_list', { p_type: recordType, p_record: recordId });
      setFiles(result?.files || []);
      setCanAdd(Boolean(result?.can_add));
      setError('');
    } catch (err: any) {
      setError(err.message || 'Files could not be loaded.');
    } finally {
      setLoading(false);
    }
  }, [recordType, recordId]);

  useEffect(() => { setLoading(true); setFiles([]); load(); }, [load]);

  const upload = async (event: ChangeEvent<HTMLInputElement>) => {
    const chosen = Array.from(event.target.files || []);
    event.target.value = '';
    if (!chosen.length) return;
    setBusy(true);
    const supabase = getSupabase();
    let added = 0;
    try {
      const tenant = await currentTenantId();
      for (const file of chosen) {
        const type = FILE_TYPES[extensionOf(file.name)];
        if (!type) { toast.error(`${file.name} was not added`, { detail: 'Add a PDF, image, text, CSV, Word, Excel or PowerPoint file.' }); continue; }
        if (file.size > MAX_BYTES) { toast.error(`${file.name} was not added`, { detail: 'Files can be up to 10 MB.' }); continue; }
        const path = `${tenant}/${recordType}/${recordId}/${crypto.randomUUID()}-${safeFileName(file.name)}`;
        const { error: upErr } = await supabase.storage.from(BUCKET).upload(path, file, { upsert: false, contentType: type });
        if (upErr) {
          toast.error(`${file.name} was not added`, { detail: 'It could not be uploaded. Your company may have used its 1 GB of space, or this record has 50 files already.' });
          continue;
        }
        try {
          await rpc('core', 'attachment_add', { p_type: recordType, p_record: recordId, p_path: path, p_name: file.name.slice(0, 200) });
          added += 1;
        } catch (err: any) {
          // Don't leave a file behind that no record points to
          await supabase.storage.from(BUCKET).remove([path]).catch(() => null);
          toast.error(`${file.name} was not added`, { detail: err.message });
        }
      }
      if (added) toast.success(added === 1 ? 'File added' : `${added} files added`);
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
    } finally {
      setBusy(false);
      await load();
    }
  };

  const open = async (f: FileRow, download: boolean) => {
    const preview = !download && PREVIEWABLE.has(f.mime_type);
    // Open the tab now so the browser doesn't block it as a pop-up
    const tab = preview ? window.open('', '_blank') : null;
    const { data, error: urlErr } = await getSupabase().storage.from(BUCKET)
      .createSignedUrl(f.storage_path, 60, preview ? undefined : { download: f.file_name });
    if (urlErr || !data?.signedUrl) {
      tab?.close();
      toast.error('That file could not be opened', { detail: 'Please try again.' });
      return;
    }
    if (tab) { tab.opener = null; tab.location.href = data.signedUrl; } else window.location.assign(data.signedUrl);
  };

  const remove = async (f: FileRow) => {
    if (!(await confirmDialog(`Delete ${f.file_name}? This cannot be undone.`))) return;
    setBusy(true);
    try {
      const result = await rpc('core', 'attachment_delete', { p_id: f.id });
      if (result?.storage_path) await getSupabase().storage.from(BUCKET).remove([result.storage_path]).catch(() => null);
      toast.success('File deleted', { detail: f.file_name });
      await load();
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
    } finally {
      setBusy(false);
    }
  };

  if (!recordId) return null;
  return (
    <>
    <section style={{ marginTop: 16 }} aria-label={title}>
      <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
        <h3 style={{ margin: 0 }}>{title}{files.length ? ` (${files.length})` : ''}</h3>
        {canAdd && (
          <>
            <button type="button" className="small" disabled={busy} onClick={() => input.current?.click()}>{busy ? 'Working...' : 'Add files'}</button>
            <input ref={input} type="file" multiple hidden onChange={upload}
              accept={Object.keys(FILE_TYPES).map((ext) => `.${ext}`).join(',')} />
          </>
        )}
      </div>
      {loading ? <p className="muted small">Loading files...</p>
        : error ? <p className="muted small">{error}</p>
        : !files.length ? <p className="muted small">No files yet.{canAdd ? ' Add contracts, photos or documents, up to 10 MB each.' : ''}</p>
        : (
          <ul style={{ listStyle: 'none', padding: 0, margin: '8px 0 0' }}>
            {files.map((f) => (
              <li key={f.id} style={{ display: 'flex', alignItems: 'center', gap: 8, padding: '6px 0', borderTop: '1px solid var(--border, rgba(0,0,0,.08))', flexWrap: 'wrap' }}>
                <div style={{ flex: '1 1 180px', minWidth: 0 }}>
                  <button type="button" className="link" style={{ background: 'none', border: 0, padding: 0, textAlign: 'left', overflowWrap: 'anywhere', cursor: 'pointer' }}
                    onClick={() => open(f, false)}>{f.file_name}</button>
                  <div className="muted small">{sizeText(Number(f.size_bytes))} · {formatDate(f.created_at)}{f.uploader ? ` · ${f.uploader}` : ''}</div>
                </div>
                <button type="button" className="small" onClick={() => open(f, true)}>Download</button>
                {f.can_delete && <button type="button" className="small" disabled={busy} onClick={() => remove(f)}>Delete</button>}
              </li>
            ))}
          </ul>
        )}
    </section>
    {comments && COMMENT_RECORD_TYPES.includes(recordType) && (
      <RecordComments recordType={recordType as CommentRecordType} recordId={recordId} />
    )}
    </>
  );
}
