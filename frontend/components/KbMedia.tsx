import { RefObject, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import { fileKind, formatBytes } from '@/components/DocsUi';
import { KB_VIDEO } from '@/components/KbMediaClean';
import d from '@/styles/docs.module.css';

// kb-media (migration 8482): picture tools, file attachments with preview and versions, uploaded and linked videos
// for knowledge base pages. Pages keep only storage paths and ids (data-kb-file, data-kb-video); links, players
// and cards are drawn when the page is shown, so nothing active is ever stored in a page.

export const KB_FILE_BUCKET = 'kb-files';
const MAX_FILE_BYTES = 25 * 1024 * 1024;
const MAX_VIDEO_BYTES = 100 * 1024 * 1024;
const MAX_PREVIEW_TEXT = 2 * 1024 * 1024;
const LINK_SECONDS = 10 * 60;
const CSV_ROWS = 200;

// The file types a page may carry, and the type each is stored as (no executables, HTML or SVG)
const FILE_TYPES: Record<string, string> = {
  pdf: 'application/pdf',
  doc: 'application/msword',
  docx: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  xls: 'application/vnd.ms-excel',
  xlsx: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  ppt: 'application/vnd.ms-powerpoint',
  pptx: 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  odt: 'application/vnd.oasis.opendocument.text',
  ods: 'application/vnd.oasis.opendocument.spreadsheet',
  odp: 'application/vnd.oasis.opendocument.presentation',
  rtf: 'application/rtf',
  csv: 'text/csv',
  txt: 'text/plain',
  md: 'text/markdown',
  json: 'application/json',
  zip: 'application/zip',
  png: 'image/png',
  jpg: 'image/jpeg',
  jpeg: 'image/jpeg',
  gif: 'image/gif',
  webp: 'image/webp',
  mp4: 'video/mp4',
  webm: 'video/webm'
};
export const FILE_ACCEPT = Object.keys(FILE_TYPES).map((e) => `.${e}`).join(',');
const extOf = (name: string) => (name.split('.').pop() || '').toLowerCase();
const isVideo = (name: string) => ['mp4', 'webm'].includes(extOf(name));
const isImage = (name: string) => ['png', 'jpg', 'jpeg', 'gif', 'webp'].includes(extOf(name));
const isText = (name: string) => ['csv', 'txt', 'md', 'json'].includes(extOf(name));
const canPreview = (name: string) => extOf(name) === 'pdf' || isImage(name) || isText(name) || isVideo(name);
const esc = (text: string) => text.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]!));

export type KbFile = { path: string; name: string; version: number; size: number; mime: string };

export async function uploadKbFile(file: File, prevPath?: string | null): Promise<KbFile> {
  const ext = extOf(file.name || '');
  const type = FILE_TYPES[ext];
  if (!type) throw new Error(`${file.name || 'That file'} can’t be added. Use PDF, Office, CSV, text, ZIP, picture or MP4/WebM video files.`);
  const cap = isVideo(file.name) ? MAX_VIDEO_BYTES : MAX_FILE_BYTES;
  if (file.size > cap) throw new Error(`${file.name} is over ${isVideo(file.name) ? '100' : '25'} MB.`);
  const path = `${await currentTenantId()}/${crypto.randomUUID()}.${ext}`;
  const { error } = await getSupabase().storage.from(KB_FILE_BUCKET).upload(path, file, { contentType: type, upsert: false });
  if (error) throw new Error(`${file.name} didn’t upload. ${error.message}`);
  return rpc<KbFile>('docs', 'kb_file_register', { p_path: path, p_name: file.name.slice(0, 200), p_prev: prevPath || null }, false);
}

// ---------- links ----------

export type Resolve = (bucket: string, path: string, download?: string) => Promise<string>;
const links = new Map<string, { url: string; until: number }>();

// Short signed link for someone signed in (storage checks the page read rules)
export const signedFileLink: Resolve = async (bucket, path, download) => {
  const key = `${bucket}|${path}|${download || ''}`;
  const hit = links.get(key);
  if (hit && hit.until > Date.now()) return hit.url;
  const { data, error } = await getSupabase().storage.from(bucket).createSignedUrl(path, LINK_SECONDS, download ? { download } : undefined);
  if (error || !data?.signedUrl) throw new Error('This file could not be opened.');
  links.set(key, { url: data.signedUrl, until: Date.now() + (LINK_SECONDS - 60) * 1000 });
  return data.signedUrl;
};

// ---------- videos by link ----------

// A YouTube, Vimeo or Loom address -> "youtube:<id>" (null for anything else)
export function parseVideoLink(raw: string): string | null {
  let url: URL;
  try { url = new URL(raw.trim()); } catch { return null; }
  if (url.protocol !== 'https:' && url.protocol !== 'http:') return null;
  const host = url.hostname.toLowerCase().replace(/^www\./, '').replace(/^m\./, '');
  const parts = url.pathname.split('/').filter(Boolean);
  let value = '';
  if (host === 'youtu.be') value = `youtube:${parts[0] || ''}`;
  else if (host === 'youtube.com' || host === 'youtube-nocookie.com') {
    const id = url.searchParams.get('v') || (['embed', 'shorts', 'live'].includes(parts[0]) ? parts[1] : '');
    value = `youtube:${id || ''}`;
  } else if (host === 'vimeo.com') value = `vimeo:${parts.find((p) => /^\d+$/.test(p)) || ''}`;
  else if (host === 'player.vimeo.com' && parts[0] === 'video') value = `vimeo:${parts[1] || ''}`;
  else if (host === 'loom.com' && ['share', 'embed'].includes(parts[0])) value = `loom:${parts[1] || ''}`;
  return KB_VIDEO.test(value) ? value : null;
}

// Only these exact player addresses are ever framed
function videoSrc(value: string): string | null {
  if (!KB_VIDEO.test(value)) return null;
  const [kind, id] = value.split(':');
  if (kind === 'youtube') return `https://www.youtube-nocookie.com/embed/${id}`;
  if (kind === 'vimeo') return `https://player.vimeo.com/video/${id}?dnt=1`;
  return `https://www.loom.com/embed/${id}`;
}
const VIDEO_NAMES: Record<string, string> = { youtube: 'YouTube', vimeo: 'Vimeo', loom: 'Loom' };

// ---------- drawing cards, players and picture sizes ----------

const el = <K extends keyof HTMLElementTagNameMap>(tag: K, props: Partial<HTMLElementTagNameMap[K]> = {}, ...kids: (Node | string)[]) => {
  const node = Object.assign(document.createElement(tag), props);
  kids.forEach((k) => node.append(k));
  return node;
};

function drawVideoLink(box: HTMLElement, editing: boolean) {
  const value = box.dataset.kbVideo || '';
  if (box.dataset.kbDrawn === value) return;
  const src = videoSrc(value);
  if (!src) { box.remove(); return; }
  box.dataset.kbDrawn = value;
  const label = `${VIDEO_NAMES[value.split(':')[0]]} video`;
  if (editing) {
    box.contentEditable = 'false';
    box.replaceChildren(el('span', { className: d.kbMediaBadge, textContent: '▶' }), el('strong', { textContent: label }));
    return;
  }
  const frame = el('iframe', { src, title: label, loading: 'lazy', referrerPolicy: 'strict-origin-when-cross-origin', allowFullscreen: true });
  frame.setAttribute('sandbox', 'allow-scripts allow-same-origin allow-presentation allow-popups');
  frame.setAttribute('allow', 'fullscreen; picture-in-picture; encrypted-media');
  box.replaceChildren(frame);
}

async function drawFileCard(card: HTMLElement, editing: boolean, resolve: Resolve) {
  const path = card.dataset.kbFile || '';
  if (card.dataset.kbDrawn === path) return;
  card.dataset.kbDrawn = path;
  const name = card.dataset.kbName || 'File';
  const size = card.dataset.kbSize ? formatBytes(card.dataset.kbSize) : '';
  if (editing) card.contentEditable = 'false';
  if (isVideo(name) && !editing) {
    try {
      const video = el('video', { controls: true, preload: 'metadata', src: await resolve(KB_FILE_BUCKET, path) });
      card.replaceChildren(video, el('span', { className: 'muted small', textContent: name }));
      card.dataset.kbPlayer = '1';
    } catch {
      card.replaceChildren(el('span', { className: 'muted', textContent: `${name}: this video could not be loaded` }));
    }
    return;
  }
  const kind = fileKind(name);
  const badge = el('span', { className: d.kbMediaBadge, textContent: kind.label });
  badge.style.setProperty('--tone', kind.tone);
  const info = el('span', { className: d.kbMediaInfo }, el('strong', { textContent: name }), el('span', { className: 'muted small', textContent: size }));
  const actions: Node[] = [];
  if (!editing) {
    if (canPreview(name)) actions.push(el('button', { type: 'button', className: 'small', textContent: 'Preview' }));
    actions.push(el('button', { type: 'button', className: 'small', textContent: 'Download' }));
    (actions[0] as HTMLElement).dataset.kbAct = canPreview(name) ? 'preview' : 'download';
    if (actions[1]) (actions[1] as HTMLElement).dataset.kbAct = 'download';
  }
  card.replaceChildren(badge, info, ...actions);
}

// Draws picture sizes, file cards and videos inside a page (editor or reading view)
export async function hydrateKbMedia(root: HTMLElement | null, resolve: Resolve = signedFileLink) {
  if (!root) return;
  const editing = root.isContentEditable;
  root.querySelectorAll<HTMLElement>('figure').forEach((fig) => { fig.style.width = fig.dataset.kbWidth || ''; });
  root.querySelectorAll<HTMLElement>('div[data-kb-video]').forEach((box) => drawVideoLink(box, editing));
  await Promise.all(Array.from(root.querySelectorAll<HTMLElement>('div[data-kb-file]')).map((card) => drawFileCard(card, editing, resolve)));
}

// ---------- lightbox and preview ----------

function openDialog(title: string, fill: (body: HTMLElement) => void | Promise<void>) {
  const dialog = el('dialog', { className: d.kbMediaDialog });
  dialog.setAttribute('aria-label', title);
  const close = el('button', { type: 'button', className: 'small', textContent: 'Close' });
  close.onclick = () => dialog.close();
  const body = el('div', { className: d.kbMediaDialogBody });
  dialog.append(el('div', { className: d.kbMediaDialogHead }, el('strong', { textContent: title }), close), body);
  dialog.addEventListener('click', (e) => { if (e.target === dialog) dialog.close(); });
  dialog.addEventListener('close', () => dialog.remove());
  document.body.appendChild(dialog);
  dialog.showModal();
  Promise.resolve(fill(body)).catch(() => body.replaceChildren(el('p', { className: 'muted', textContent: 'This could not be shown. Try Download instead.' })));
}

export function openLightbox(src: string, alt: string) {
  openDialog(alt || 'Picture', (body) => { body.append(el('img', { src, alt, className: d.kbMediaLightbox })); });
}

function parseCsv(text: string): string[][] {
  const rows: string[][] = [];
  let row: string[] = [];
  let cell = '';
  let quoted = false;
  for (let i = 0; i < text.length && rows.length < CSV_ROWS; i += 1) {
    const c = text[i];
    if (quoted) {
      if (c === '"' && text[i + 1] === '"') { cell += '"'; i += 1; } else if (c === '"') quoted = false; else cell += c;
    } else if (c === '"') quoted = true;
    else if (c === ',') { row.push(cell); cell = ''; }
    else if (c === '\n' || c === '\r') {
      if (c === '\r' && text[i + 1] === '\n') i += 1;
      row.push(cell); rows.push(row); row = []; cell = '';
    } else cell += c;
  }
  if ((cell || row.length) && rows.length < CSV_ROWS) { row.push(cell); rows.push(row); }
  return rows;
}

function csvTable(rows: string[][]) {
  const table = el('table');
  rows.forEach((cells, i) => {
    const tr = el('tr');
    cells.forEach((value) => tr.append(el(i === 0 ? 'th' : 'td', { textContent: value })));
    table.append(tr);
  });
  return el('div', { className: d.kbMediaTableWrap }, table);
}

export async function downloadFile(path: string, name: string, resolve: Resolve = signedFileLink) {
  const url = await resolve(KB_FILE_BUCKET, path, name);
  const a = el('a', { href: url, rel: 'noopener noreferrer', target: '_blank' });
  a.download = name;
  document.body.appendChild(a);
  a.click();
  a.remove();
}

export function previewFile(path: string, name: string, size: number, resolve: Resolve = signedFileLink) {
  openDialog(name, async (body) => {
    const url = await resolve(KB_FILE_BUCKET, path);
    const ext = extOf(name);
    if (ext === 'pdf') {
      // A browser's PDF viewer will not run inside a sandboxed frame. The bucket only holds the listed types,
      // so this link can only ever be a PDF from our own storage.
      body.append(el('iframe', { src: url, title: name, className: d.kbMediaPdf }));
    } else if (isImage(name)) {
      body.append(el('img', { src: url, alt: name, className: d.kbMediaLightbox }));
    } else if (isVideo(name)) {
      body.append(el('video', { src: url, controls: true, className: d.kbMediaLightbox }));
    } else if (isText(name)) {
      if (size > MAX_PREVIEW_TEXT) { body.append(el('p', { className: 'muted', textContent: 'This file is too big to show here. Use Download.' })); return; }
      const response = await fetch(url);
      if (!response.ok) throw new Error('missing');
      const text = await response.text();
      body.append(ext === 'csv' ? csvTable(parseCsv(text)) : el('pre', { textContent: text.slice(0, MAX_PREVIEW_TEXT) }));
    } else {
      const kind = fileKind(name);
      const badge = el('span', { className: d.kbMediaBadge, textContent: kind.label });
      badge.style.setProperty('--tone', kind.tone);
      const get = el('button', { type: 'button', className: 'primary', textContent: 'Download' });
      get.onclick = () => { downloadFile(path, name, resolve).catch(() => undefined); };
      body.append(el('div', { className: d.kbMediaCard }, badge, el('span', { textContent: 'This kind of file can’t be shown here. Download it to open it.' }), get));
    }
  });
}

// Reading view: click a picture to see it large; Preview and Download on file cards
export function attachMediaClicks(root: HTMLElement, resolve: Resolve = signedFileLink) {
  const onClick = (event: MouseEvent) => {
    if (root.isContentEditable) return;
    const target = event.target as HTMLElement;
    const act = target.closest<HTMLElement>('[data-kb-act]');
    const card = act?.closest<HTMLElement>('div[data-kb-file]');
    if (act && card) {
      event.preventDefault();
      const path = card.dataset.kbFile || '';
      const name = card.dataset.kbName || 'File';
      if (act.dataset.kbAct === 'preview') previewFile(path, name, Number(card.dataset.kbSize || 0), resolve);
      else downloadFile(path, name, resolve).catch(() => undefined);
      return;
    }
    const img = target.closest<HTMLImageElement>('img[data-kb-image]');
    if (img && img.src && !target.closest('a')) openLightbox(img.src, img.alt);
  };
  root.addEventListener('click', onClick);
  return () => root.removeEventListener('click', onClick);
}

// ---------- public share pages ----------

// Asks the server for short links to this page's pictures and files (only those inside the share), then draws them.
// Anything without a link is taken off the page.
export async function hydrateSharedMedia(root: HTMLElement | null, token: string, pageId: string) {
  if (!root) return () => undefined;
  let urls: Record<string, string> = {};
  try {
    const res = await fetch('/api/kb/share-media', {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ token, page: pageId })
    });
    const out = res.ok ? await res.json() : null;
    urls = out && typeof out.urls === 'object' && out.urls ? out.urls : {};
  } catch {
    urls = {};
  }
  const resolve: Resolve = async (_bucket, path) => {
    if (!urls[path]) throw new Error('missing');
    return urls[path];
  };
  root.querySelectorAll<HTMLImageElement>('img[data-kb-image]').forEach((img) => {
    const url = urls[img.dataset.kbImage || ''];
    if (url) img.src = url;
    else (img.closest('figure') || img).remove();
  });
  root.querySelectorAll<HTMLElement>('div[data-kb-file]').forEach((card) => { if (!urls[card.dataset.kbFile || '']) card.remove(); });
  await hydrateKbMedia(root, resolve);
  return attachMediaClicks(root, resolve);
}

// ---------- editor: picture tools, files and videos ----------

type KitHooks = { putRange: () => void; keepRange: () => void; uploadImage: (file: File) => Promise<string>; hydrate: () => void };
const WIDTHS = ['25%', '50%', '75%', '100%'];
const ALIGNS: [string, string][] = [['left', 'Left'], ['center', 'Centre'], ['right', 'Right']];

function figureOf(img: HTMLImageElement): HTMLElement {
  const parent = img.parentElement;
  if (parent && parent.tagName === 'FIGURE') return parent;
  const fig = document.createElement('figure');
  img.replaceWith(fig);
  fig.appendChild(img);
  return fig;
}

export function useKbMediaTools(box: RefObject<HTMLDivElement | null>, changed: () => void, hooks: KitHooks) {
  const [picked, setPicked] = useState<HTMLImageElement | null>(null);
  const [, redraw] = useState(0);
  const [busy, setBusy] = useState('');
  const [error, setError] = useState('');
  const fileInput = useRef<HTMLInputElement>(null);
  const videoInput = useRef<HTMLInputElement>(null);
  const replaceInput = useRef<HTMLInputElement>(null);
  const hook = useRef(hooks);
  hook.current = hooks;

  useEffect(() => {
    const root = box.current;
    if (!root) return;
    const onClick = (event: MouseEvent) => {
      const img = (event.target as HTMLElement).closest<HTMLImageElement>('img[data-kb-image]');
      setPicked(img && root.contains(img) ? img : null);
    };
    root.addEventListener('click', onClick);
    return () => root.removeEventListener('click', onClick);
  }, [box]);

  const edit = (run: (img: HTMLImageElement) => void) => {
    if (!picked || !box.current?.contains(picked)) { setPicked(null); return; }
    run(picked);
    changed();
    redraw((n) => n + 1);
  };
  const setWidth = (value: string) => edit((img) => { const fig = figureOf(img); fig.dataset.kbWidth = value; fig.style.width = value; });
  const setAlign = (value: string) => edit((img) => { figureOf(img).dataset.kbAlign = value; });
  const toggleCaption = () => edit((img) => {
    const fig = figureOf(img);
    const caption = fig.querySelector('figcaption');
    if (caption) caption.remove();
    else fig.appendChild(Object.assign(document.createElement('figcaption'), { textContent: 'Write a caption' }));
  });
  const remove = () => { edit((img) => (img.parentElement?.tagName === 'FIGURE' ? img.parentElement : img).remove()); setPicked(null); };

  const insertFiles = useCallback(async (files: File[]) => {
    setError('');
    for (const file of files) {
      try {
        setBusy(`Uploading ${file.name}…`);
        const same = Array.from(box.current?.querySelectorAll<HTMLElement>('div[data-kb-file]') || [])
          .filter((c) => (c.dataset.kbName || '').toLowerCase() === file.name.toLowerCase());
        const saved = await uploadKbFile(file, same[0]?.dataset.kbFile);
        if (same.length && saved.version > 1) {
          same.forEach((c) => { c.dataset.kbFile = saved.path; c.dataset.kbSize = String(saved.size); delete c.dataset.kbDrawn; });
          setBusy(`Saved as version ${saved.version} of ${saved.name}`);
        } else {
          hook.current.putRange();
          document.execCommand('insertHTML', false,
            `<div data-kb-file="${esc(saved.path)}" data-kb-name="${esc(saved.name)}" data-kb-size="${saved.size}">${esc(saved.name)}</div><p><br></p>`);
          hook.current.keepRange();
          setBusy('');
        }
      } catch (err: any) {
        setError(err.message);
        setBusy('');
      }
    }
    hook.current.hydrate();
    changed();
  }, [box, changed]);

  const embedVideo = () => {
    hook.current.keepRange();
    const link = window.prompt('Paste a YouTube, Vimeo or Loom link');
    if (!link) return;
    const value = parseVideoLink(link);
    if (!value) { setError('Only YouTube, Vimeo and Loom video links can be added.'); return; }
    setError('');
    hook.current.putRange();
    document.execCommand('insertHTML', false, `<div data-kb-video="${value}">Video</div><p><br></p>`);
    hook.current.hydrate();
    changed();
  };

  const replace = async (file: File | undefined) => {
    if (!file || !picked) return;
    try {
      setBusy('Uploading picture…');
      const path = await hook.current.uploadImage(file);
      edit((img) => { img.setAttribute('data-kb-image', path); img.removeAttribute('src'); });
      hook.current.hydrate();
      setBusy('');
    } catch (err: any) {
      setError(err.message);
      setBusy('');
    }
  };

  const rect = picked && box.current?.contains(picked) ? picked.getBoundingClientRect() : null;
  const fig = picked?.parentElement?.tagName === 'FIGURE' ? picked.parentElement : null;
  const overlays = (
    <>
      <input ref={fileInput} type="file" accept={FILE_ACCEPT} multiple hidden
        onChange={(e) => { const files = Array.from(e.target.files || []); e.target.value = ''; insertFiles(files); }} />
      <input ref={videoInput} type="file" accept="video/mp4,video/webm" hidden
        onChange={(e) => { const files = Array.from(e.target.files || []); e.target.value = ''; insertFiles(files); }} />
      <input ref={replaceInput} type="file" accept="image/png,image/jpeg,image/gif,image/webp" hidden
        onChange={(e) => { const f = e.target.files?.[0]; e.target.value = ''; replace(f); }} />
      {(busy || error) && <p className={error ? d.flag : 'muted'} role="status" style={{ margin: '6px 0' }}>{error || busy}</p>}
      {picked && rect && (
        <div className={d.kbPictureBar} role="toolbar" aria-label="Picture" style={{ left: Math.max(8, rect.left), top: rect.bottom + 6 }}
          onMouseDown={(e) => { if ((e.target as HTMLElement).tagName !== 'INPUT') e.preventDefault(); }}>
          <span className="muted small">Width</span>
          {WIDTHS.map((w) => <button key={w} type="button" className="small" aria-pressed={fig?.dataset.kbWidth === w} onClick={() => setWidth(w)}>{w}</button>)}
          <input type="number" min={50} max={2000} step={10} placeholder="px" aria-label="Width in pixels" style={{ width: 70 }}
            onKeyDown={(e) => { if (e.key === 'Enter') { e.preventDefault(); const n = Math.round(Number((e.target as HTMLInputElement).value)); if (n >= 50 && n <= 2000) setWidth(`${n}px`); } }} />
          {ALIGNS.map(([v, label]) => <button key={v} type="button" className="small" aria-pressed={fig?.dataset.kbAlign === v} onClick={() => setAlign(v)}>{label}</button>)}
          <button type="button" className="small" onClick={toggleCaption}>{fig?.querySelector('figcaption') ? 'Remove caption' : 'Caption'}</button>
          <input key={picked.dataset.kbImage} defaultValue={picked.alt} placeholder="Alt text (describe the picture)" aria-label="Alt text" maxLength={200}
            onChange={(e) => { picked.alt = e.target.value; changed(); }} />
          <button type="button" className="small" onClick={() => replaceInput.current?.click()}>Replace</button>
          <button type="button" className="small danger" onClick={remove}>Delete</button>
          <button type="button" className="small" aria-label="Close picture tools" onClick={() => setPicked(null)}>✕</button>
        </div>
      )}
    </>
  );

  return {
    insertFiles,
    pickFile: () => { hook.current.keepRange(); fileInput.current?.click(); },
    pickVideo: () => { hook.current.keepRange(); videoInput.current?.click(); },
    embedVideo,
    overlays
  };
}

// ---------- the page's Attachments list (every version) ----------

type Series = { series_id: string; name: string; versions: { path: string; version: number; name: string; size: number; mime: string; created_at: string }[] };

export function KbAttachments({ html }: { html: string | null }) {
  const paths = useMemo(() => {
    if (!html || typeof window === 'undefined') return [];
    const doc = new DOMParser().parseFromString(html, 'text/html');
    return Array.from(new Set(Array.from(doc.querySelectorAll<HTMLElement>('div[data-kb-file]')).map((c) => c.dataset.kbFile || ''))).filter(Boolean).slice(0, 100);
  }, [html]);
  const [list, setList] = useState<Series[] | null>(null);

  useEffect(() => {
    let live = true;
    if (paths.length === 0) { setList([]); return; }
    rpc<Series[]>('docs', 'kb_file_versions', { p_paths: paths }, false)
      .then((rows) => { if (live) setList(Array.isArray(rows) ? rows : []); })
      .catch(() => { if (live) setList([]); });
    return () => { live = false; };
  }, [paths]);

  if (!list || list.length === 0) return null;
  const actions = (v: Series['versions'][number]) => (
    <>
      {canPreview(v.name) && <button type="button" className="small" onClick={() => previewFile(v.path, v.name, v.size)}>Preview</button>}
      <button type="button" className="small" onClick={() => downloadFile(v.path, v.name).catch(() => undefined)}>Download</button>
    </>
  );
  return (
    <section className="card" aria-label="Attachments" style={{ marginTop: 12 }}>
      <h3 style={{ marginTop: 0 }}>Attachments ({list.length})</h3>
      <ul className={d.kbAttachList}>
        {list.map((s) => {
          const [latest, ...older] = s.versions;
          return (
            <li key={s.series_id}>
              <div className={d.kbMediaCard}>
                <span className={d.kbMediaInfo}><strong>{latest.name}</strong>
                  <span className="muted small">{formatBytes(latest.size)} · version {latest.version} · {new Date(latest.created_at).toLocaleDateString()}</span></span>
                {actions(latest)}
              </div>
              {older.length > 0 && (
                <details>
                  <summary className="muted small">Older versions ({older.length})</summary>
                  <ul className={d.kbAttachList}>
                    {older.map((v) => (
                      <li key={v.path} className={d.kbMediaCard}>
                        <span className={d.kbMediaInfo}><span>Version {v.version}</span>
                          <span className="muted small">{formatBytes(v.size)} · {new Date(v.created_at).toLocaleDateString()}</span></span>
                        {actions(v)}
                      </li>
                    ))}
                  </ul>
                </details>
              )}
            </li>
          );
        })}
      </ul>
    </section>
  );
}
