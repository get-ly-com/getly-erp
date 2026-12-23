import { useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { currentTenantId } from '@/lib/db';
import { safeFileName } from '@/lib/people';
import { saveFetched } from '@/lib/saveFile';
import { getSupabase } from '@/lib/supabase';
import s from '@/styles/discuss.module.css';

// Files in Team chat. They go to the private discuss-files bucket under <company>/<channel>/<uuid>-<name>;
// the bucket's rules let only members of that channel upload or read them, and post_message
// checks each one again before it is attached.

const BUCKET = 'discuss-files';
export const MAX_FILES = 10;
export const MAX_BYTES = 25 * 1024 * 1024;
const LINK_SECONDS = 60 * 60;

export type FileRef = { path: string; name: string; size: number; mime: string };
export type Upload = { key: string; name: string; size: number; state: 'uploading' | 'done' | 'failed'; file?: FileRef; error?: string };

const newId = () => (typeof crypto !== 'undefined' && 'randomUUID' in crypto ? crypto.randomUUID() : `${Date.now()}-${Math.random().toString(16).slice(2)}`);

export const sizeLabel = (bytes: number) => {
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${Math.round(bytes / 1024)} KB`;
  return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
};

const isImage = (mime: string) => /^image\/(png|jpe?g|gif|webp)$/i.test(mime);

export async function uploadFile(channelId: string, file: File): Promise<FileRef> {
  if (file.size > MAX_BYTES) throw new Error(`${file.name} is over 25 MB`);
  const tenant = await currentTenantId();
  if (!tenant) throw new Error('No company is open');
  const name = safeFileName(file.name) || 'file';
  const path = `${tenant}/${channelId}/${newId()}-${name}`;
  const mime = file.type || 'application/octet-stream';
  const { error } = await getSupabase().storage.from(BUCKET).upload(path, file, { upsert: false, contentType: mime });
  if (error) throw new Error(error.message);
  return { path, name: file.name.slice(0, 200), size: file.size, mime };
}

// Signed links last an hour; each one is fetched once per page visit
const links = new Map<string, Promise<string>>();
const linkFor = (path: string) => {
  let link = links.get(path);
  if (!link) {
    link = getSupabase().storage.from(BUCKET).createSignedUrl(path, LINK_SECONDS).then(({ data, error }) => {
      if (error || !data) throw new Error(error?.message || 'File not available');
      return data.signedUrl;
    });
    link.catch(() => links.delete(path));
    links.set(path, link);
  }
  return link;
};

async function download(file: FileRef) {
  try {
    const { data, error } = await getSupabase().storage.from(BUCKET).createSignedUrl(file.path, 60, { download: file.name });
    if (error || !data) throw new Error(error?.message || 'File not available');
    if (saveFetched(data.signedUrl, file.name)) return;
    window.open(data.signedUrl, '_blank', 'noopener');
  } catch (err: any) {
    toast.error('Could not open the file', { detail: err.message });
  }
}

function ImageFile({ file }: { file: FileRef }) {
  const [url, setUrl] = useState<string | null>(null);
  const [failed, setFailed] = useState(false);
  useEffect(() => {
    let live = true;
    linkFor(file.path).then((u) => { if (live) setUrl(u); }).catch(() => { if (live) setFailed(true); });
    return () => { live = false; };
  }, [file.path]);
  if (failed) return <FileChip file={file} />;
  return (
    <a className={s.imageFile} href={url || undefined} target="_blank" rel="noopener noreferrer" aria-label={`Open image ${file.name}`}>
      {url ? <img src={url} alt={file.name} loading="lazy" /> : <span className={s.imageWait} aria-hidden="true" />}
    </a>
  );
}

function FileChip({ file }: { file: FileRef }) {
  const ext = (file.name.split('.').pop() || 'file').slice(0, 4).toUpperCase();
  return (
    <button type="button" className={s.fileChip} onClick={() => download(file)} aria-label={`Download ${file.name}, ${sizeLabel(file.size)}`}>
      <span className={s.fileExt} aria-hidden="true">{ext}</span>
      <span className={s.fileText}><strong>{file.name}</strong><span className="muted">{sizeLabel(file.size)}</span></span>
    </button>
  );
}

export function FileList({ files }: { files: FileRef[] }) {
  if (!files?.length) return null;
  const images = files.filter((f) => isImage(f.mime));
  const others = files.filter((f) => !isImage(f.mime));
  return (
    <div className={s.files}>
      {images.length > 0 && <div className={s.imageRow}>{images.map((f) => <ImageFile key={f.path} file={f} />)}</div>}
      {others.map((f) => <FileChip key={f.path} file={f} />)}
    </div>
  );
}

// The files waiting in a composer, before Send
export function PendingFiles({ uploads, onRemove }: { uploads: Upload[]; onRemove: (key: string) => void }) {
  if (!uploads.length) return null;
  return (
    <ul className={s.pending} aria-label="Files to send">
      {uploads.map((u) => (
        <li key={u.key} className={`${s.pendingFile} ${u.state === 'failed' ? s.pendingBad : ''}`}>
          <span className={s.fileText}>
            <strong>{u.name}</strong>
            <span className="muted">{u.state === 'uploading' ? 'Uploading…' : u.state === 'failed' ? (u.error || 'Upload failed') : sizeLabel(u.size)}</span>
          </span>
          <button type="button" className={s.iconButton} aria-label={`Remove ${u.name}`} onClick={() => onRemove(u.key)}>×</button>
        </li>
      ))}
    </ul>
  );
}

// Upload state for one composer: add files, remove them, and hand back the finished ones on send
export function useUploads(channelId: string) {
  const [uploads, setUploads] = useState<Upload[]>([]);

  const add = (list: FileList | File[]) => {
    const incoming = Array.from(list);
    if (!incoming.length) return;
    const room = MAX_FILES - uploads.length;
    if (room <= 0) { toast.error(`Up to ${MAX_FILES} files per message`); return; }
    if (incoming.length > room) toast.error(`Only the first ${room} added`, { detail: `Up to ${MAX_FILES} files per message` });
    incoming.slice(0, room).forEach((file) => {
      const key = newId();
      setUploads((cur) => [...cur, { key, name: file.name, size: file.size, state: 'uploading' }]);
      uploadFile(channelId, file)
        .then((ref) => setUploads((cur) => cur.map((u) => (u.key === key ? { ...u, state: 'done', file: ref } : u))))
        .catch((err) => setUploads((cur) => cur.map((u) => (u.key === key ? { ...u, state: 'failed', error: err.message } : u))));
    });
  };

  const remove = (key: string) => {
    const gone = uploads.find((u) => u.key === key);
    setUploads((cur) => cur.filter((u) => u.key !== key));
    if (gone?.file) getSupabase().storage.from(BUCKET).remove([gone.file.path]).catch(() => undefined);
  };

  const busy = uploads.some((u) => u.state === 'uploading');
  const ready = uploads.filter((u) => u.state === 'done' && u.file).map((u) => u.file!) as FileRef[];
  const clear = () => setUploads([]);
  return { uploads, add, remove, busy, ready, clear };
}
