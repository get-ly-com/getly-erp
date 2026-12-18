import { KeyboardEvent, RefObject, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import { ago, select } from '@/components/DocsUi';
import d from '@/styles/docs.module.css';
import { attachMediaClicks, hydrateKbMedia, useKbMediaTools } from '@/components/KbMedia';   // kb-media

// Editor extras for knowledge base pages (migration 8472):
//   pictures (upload, paste, drag and drop), saved drafts, the "/" menu and Confluence-style blocks
//   (panels, expand sections, status labels, table of contents, page links, dates).
// Pages keep only the picture's storage path (data-kb-image); a short-lived link is fetched each time it is shown.

export const KB_IMAGE_BUCKET = 'kb-images';
const MAX_IMAGE_BYTES = 10 * 1024 * 1024;
const IMAGE_TYPES: Record<string, string> = { 'image/png': 'png', 'image/jpeg': 'jpg', 'image/gif': 'gif', 'image/webp': 'webp' };
const LINK_SECONDS = 60 * 60;

// ---------- pictures ----------

export async function uploadKbImage(file: File): Promise<string> {
  const ext = IMAGE_TYPES[file.type];
  if (!ext) throw new Error(`${file.name || 'That file'} is not a picture we can show. Use PNG, JPG, GIF or WebP.`);
  if (file.size > MAX_IMAGE_BYTES) throw new Error(`${file.name || 'That picture'} is over 10 MB.`);
  const path = `${await currentTenantId()}/${crypto.randomUUID()}.${ext}`;
  const { error } = await getSupabase().storage.from(KB_IMAGE_BUCKET).upload(path, file, { contentType: file.type, upsert: false });
  if (error) throw new Error(`The picture didn’t upload. ${error.message}`);
  return path;
}

const linkCache = new Map<string, { url: string; until: number }>();

async function signedLink(path: string): Promise<string> {
  const hit = linkCache.get(path);
  if (hit && hit.until > Date.now()) return hit.url;
  const { data, error } = await getSupabase().storage.from(KB_IMAGE_BUCKET).createSignedUrl(path, LINK_SECONDS);
  if (error || !data?.signedUrl) throw new Error('missing');
  linkCache.set(path, { url: data.signedUrl, until: Date.now() + (LINK_SECONDS - 120) * 1000 });
  return data.signedUrl;
}

// Fills in the picture links inside a page (only for pictures that have none yet)
export async function hydrateKbImages(root: HTMLElement | null) {
  if (!root) return;
  hydrateKbMedia(root);   // kb-media: picture sizes, file cards, videos
  const images = Array.from(root.querySelectorAll<HTMLImageElement>('img[data-kb-image]')).filter((img) => !img.getAttribute('src'));
  await Promise.all(images.map(async (img) => {
    try {
      img.src = await signedLink(img.dataset.kbImage || '');
    } catch {
      img.alt = 'This picture could not be loaded';
    }
  }));
}

// ---------- reading view: pictures, contents list, page links ----------

const slug = (text: string, used: Set<string>) => {
  const base = `h-${text.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '').slice(0, 40) || 'section'}`;
  let id = base;
  for (let n = 2; used.has(id); n += 1) id = `${base}-${n}`;
  used.add(id);
  return id;
};

function renderToc(root: HTMLElement) {
  const boxes = root.querySelectorAll<HTMLElement>('div[data-kb-toc]');
  if (boxes.length === 0) return;
  const used = new Set<string>();
  const headings = Array.from(root.querySelectorAll<HTMLElement>('h2, h3')).filter((h) => (h.textContent || '').trim());
  headings.forEach((h) => { h.id = slug(h.textContent || '', used); });
  boxes.forEach((box) => {
    box.replaceChildren();
    const title = document.createElement('strong');
    title.textContent = 'On this page';
    box.appendChild(title);
    if (headings.length === 0) {
      const empty = document.createElement('p');
      empty.textContent = 'Add headings to this page and they will be listed here.';
      box.appendChild(empty);
      return;
    }
    const list = document.createElement('ul');
    headings.forEach((h) => {
      const item = document.createElement('li');
      if (h.tagName === 'H3') item.dataset.level = '3';
      const link = document.createElement('a');
      link.href = `#${h.id}`;
      link.textContent = h.textContent || '';
      item.appendChild(link);
      list.appendChild(item);
    });
    box.appendChild(list);
  });
}

// Use on the element that shows a page. Re-runs when the page text changes.
export function useKbView(ref: RefObject<HTMLElement | null>, html: string | null, onOpenPage: (id: string) => void) {
  const open = useRef(onOpenPage);
  open.current = onOpenPage;
  useEffect(() => {
    const root = ref.current;
    if (!root || html === null) return;
    renderToc(root);
    hydrateKbImages(root);
    const onClick = (event: MouseEvent) => {
      const target = event.target as HTMLElement;
      const pageLink = target.closest<HTMLAnchorElement>('a[data-kb-page]');
      if (pageLink && !event.ctrlKey && !event.metaKey && !event.shiftKey) {
        event.preventDefault();
        open.current(pageLink.dataset.kbPage || '');
        return;
      }
      const tocLink = target.closest<HTMLAnchorElement>('div[data-kb-toc] a[href^="#"]');
      if (tocLink) {
        event.preventDefault();
        root.querySelector(`[id="${CSS.escape(tocLink.getAttribute('href')!.slice(1))}"]`)?.scrollIntoView({ behavior: 'smooth', block: 'start' });
      }
    };
    root.addEventListener('click', onClick);
    const offMedia = attachMediaClicks(root);   // kb-media: lightbox, file preview and download
    return () => { root.removeEventListener('click', onClick); offMedia(); };
  }, [ref, html]);
}

// ---------- the "/" menu ----------

const esc = (text: string) => text.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]!));
const html = (markup: string) => document.execCommand('insertHTML', false, markup);
const block = (tag: string) => document.execCommand('formatBlock', false, tag);
const panel = (kind: string) => html(`<div data-kb-panel="${kind}"><p>Write here</p></div><p><br></p>`);
const status = (colour: string, label: string) => html(`<span data-kb-status="${colour}">${label}</span>&nbsp;`);
const TABLE = '<table><thead><tr><th>Heading</th><th>Heading</th><th>Heading</th></tr></thead><tbody><tr><td><br></td><td><br></td><td><br></td></tr><tr><td><br></td><td><br></td><td><br></td></tr></tbody></table><p><br></p>';

type Action = 'image' | 'page-link' | 'file' | 'video' | 'video-link' | (() => void);   // kb-media: file, video, video-link
type Command = { id: string; label: string; hint: string; words: string; run: Action };

const COMMANDS: Command[] = [
  { id: 'h2', label: 'Heading', hint: 'Big section title', words: 'heading title h2', run: () => block('h2') },
  { id: 'h3', label: 'Small heading', hint: 'Sub-section title', words: 'heading subheading h3', run: () => block('h3') },
  { id: 'ul', label: 'Bulleted list', hint: 'A simple list', words: 'list bullet', run: () => document.execCommand('insertUnorderedList') },
  { id: 'ol', label: 'Numbered list', hint: 'A list with numbers', words: 'list numbered ordered', run: () => document.execCommand('insertOrderedList') },
  { id: 'todo', label: 'To-do', hint: 'Checklist item', words: 'todo task checklist checkbox', run: () => html('<ul><li>☐ </li></ul>') },
  { id: 'table', label: 'Table', hint: 'Rows and columns', words: 'table grid', run: () => html(TABLE) },
  { id: 'code', label: 'Code', hint: 'Fixed-width text block', words: 'code snippet pre', run: () => block('pre') },
  { id: 'hr', label: 'Divider', hint: 'A line across the page', words: 'divider line rule hr', run: () => html('<hr><p><br></p>') },
  { id: 'quote', label: 'Quote', hint: 'Quoted words', words: 'quote blockquote', run: () => block('blockquote') },
  { id: 'image', label: 'Picture', hint: 'Upload a picture (up to 10 MB)', words: 'image picture photo upload', run: 'image' },
  // kb-media
  { id: 'file', label: 'File', hint: 'Attach a PDF, Office, CSV, text or ZIP file (up to 25 MB)', words: 'file attachment attach pdf upload document', run: 'file' },
  { id: 'video', label: 'Video', hint: 'Upload an MP4 or WebM video (up to 100 MB)', words: 'video movie upload mp4', run: 'video' },
  { id: 'video-link', label: 'Embed video link', hint: 'YouTube, Vimeo or Loom', words: 'video embed youtube vimeo loom link', run: 'video-link' },
  { id: 'info', label: 'Info panel', hint: 'Blue box for useful facts', words: 'info panel callout', run: () => panel('info') },
  { id: 'note', label: 'Note panel', hint: 'Purple box for side notes', words: 'note panel callout', run: () => panel('note') },
  { id: 'warning', label: 'Warning panel', hint: 'Amber box for things to watch', words: 'warning caution panel callout', run: () => panel('warning') },
  { id: 'success', label: 'Success panel', hint: 'Green box for good news', words: 'success tip panel callout', run: () => panel('success') },
  { id: 'expand', label: 'Expand section', hint: 'Hidden text readers can open', words: 'expand collapse details toggle', run: () => html('<details><summary>Click to show more</summary><p>Hidden text</p></details><p><br></p>') },
  { id: 'st-done', label: 'Status: Done', hint: 'Green label', words: 'status label lozenge done', run: () => status('green', 'DONE') },
  { id: 'st-progress', label: 'Status: In progress', hint: 'Blue label', words: 'status label lozenge progress', run: () => status('blue', 'IN PROGRESS') },
  { id: 'st-waiting', label: 'Status: Waiting', hint: 'Yellow label', words: 'status label lozenge waiting', run: () => status('yellow', 'WAITING') },
  { id: 'st-blocked', label: 'Status: Blocked', hint: 'Red label', words: 'status label lozenge blocked', run: () => status('red', 'BLOCKED') },
  { id: 'toc', label: 'Table of contents', hint: 'Lists this page’s headings', words: 'toc contents index', run: () => html('<div data-kb-toc="1"><p>Table of contents (filled in when the page is shown)</p></div><p><br></p>') },
  { id: 'page', label: 'Link to a page', hint: 'Another knowledge base page', words: 'link page mention', run: 'page-link' },
  {
    id: 'date', label: 'Today’s date', hint: 'Adds a date stamp', words: 'date today time',
    run: () => {
      const now = new Date();
      const iso = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}-${String(now.getDate()).padStart(2, '0')}`;
      html(`<time datetime="${iso}">${esc(now.toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' }))}</time>&nbsp;`);
    }
  }
];

type SlashState = { node: Text; start: number; query: string; x: number; y: number };

// Everything the editor needs for "/", pictures and page links. The editor calls the handlers it gets back
// and renders `overlays`.
export function useEditorKit(box: RefObject<HTMLDivElement | null>, changed: () => void) {
  const [slash, setSlash] = useState<SlashState | null>(null);
  const [active, setActive] = useState(0);
  const [picking, setPicking] = useState(false);
  const [busy, setBusy] = useState('');
  const [error, setError] = useState('');
  const saved = useRef<Range | null>(null);
  const fileInput = useRef<HTMLInputElement>(null);

  const matches = useMemo(() => {
    if (!slash) return [];
    const q = slash.query.trim().toLowerCase();
    return COMMANDS.filter((c) => !q || c.label.toLowerCase().includes(q) || c.words.includes(q));
  }, [slash]);

  const keepRange = () => {
    const sel = window.getSelection();
    if (sel && sel.rangeCount && box.current?.contains(sel.anchorNode)) saved.current = sel.getRangeAt(0).cloneRange();
  };
  const putRange = () => {
    box.current?.focus();
    const sel = window.getSelection();
    if (saved.current && sel) { sel.removeAllRanges(); sel.addRange(saved.current); }
  };

  // kb-media: picture tools, files and videos
  const media = useKbMediaTools(box, changed, { putRange: () => putRange(), keepRange: () => keepRange(), uploadImage: (f) => uploadKbImage(f), hydrate: () => { hydrateKbImages(box.current); } });

  const insertFiles = useCallback(async (files: File[]) => {
    const pictures = files.filter((f) => f.type.startsWith('image/'));
    const others = files.filter((f) => !f.type.startsWith('image/'));   // kb-media
    if (others.length) await media.insertFiles(others);
    if (pictures.length === 0) return others.length > 0;
    setError('');
    for (const file of pictures) {
      try {
        setBusy(`Uploading ${file.name || 'picture'}…`);
        const path = await uploadKbImage(file);
        putRange();
        html(`<img data-kb-image="${esc(path)}" alt="${esc((file.name || 'Picture').replace(/\.[^.]+$/, '').slice(0, 120))}"><p><br></p>`);
        keepRange();
      } catch (err: any) {
        setError(err.message);
      }
    }
    setBusy('');
    await hydrateKbImages(box.current);
    changed();
    return true;
  }, [box, changed, media.insertFiles]);

  const choose = (command: Command) => {
    const state = slash;
    setSlash(null);
    box.current?.focus();
    if (state) {
      // Remove the "/word" that opened the menu
      const end = Math.min(state.node.length, state.start + 1 + state.query.length);
      const range = document.createRange();
      range.setStart(state.node, state.start);
      range.setEnd(state.node, end);
      range.deleteContents();
      const sel = window.getSelection();
      sel?.removeAllRanges();
      sel?.addRange(range);
    }
    keepRange();
    if (command.run === 'image') fileInput.current?.click();
    else if (command.run === 'page-link') setPicking(true);
    else if (command.run === 'file') media.pickFile();   // kb-media
    else if (command.run === 'video') media.pickVideo();
    else if (command.run === 'video-link') media.embedVideo();
    else { command.run(); changed(); }
  };

  const onInput = () => {
    changed();
    hydrateKbImages(box.current);
    const sel = window.getSelection();
    const node = sel?.anchorNode;
    if (!sel || !sel.isCollapsed || !node || node.nodeType !== Node.TEXT_NODE || !box.current?.contains(node)) { setSlash(null); return; }
    const before = (node as Text).data.slice(0, sel.anchorOffset);
    const found = before.match(/(^|[\s ])\/([a-z0-9 ]{0,24})$/i);
    if (!found || found[2].startsWith(' ')) { setSlash(null); return; }
    const rect = sel.getRangeAt(0).getBoundingClientRect();
    setSlash({ node: node as Text, start: before.length - found[2].length - 1, query: found[2], x: rect.left, y: rect.bottom + 4 });
    setActive(0);
  };

  const onKeyDown = (event: KeyboardEvent<HTMLDivElement>) => {
    if (!slash) return;
    if (event.key === 'Escape') { event.preventDefault(); setSlash(null); return; }
    if (matches.length === 0) return;
    if (event.key === 'ArrowDown') { event.preventDefault(); setActive((i) => (i + 1) % matches.length); }
    else if (event.key === 'ArrowUp') { event.preventDefault(); setActive((i) => (i - 1 + matches.length) % matches.length); }
    else if (event.key === 'Enter' || event.key === 'Tab') { event.preventDefault(); choose(matches[Math.min(active, matches.length - 1)]); }
  };

  const listId = 'kb-slash-menu';
  const overlays = (
    <>
      <input ref={fileInput} type="file" accept="image/png,image/jpeg,image/gif,image/webp" multiple hidden
        onChange={(e) => { const files = Array.from(e.target.files || []); e.target.value = ''; insertFiles(files); }} />
      {(busy || error) && <p className={error ? d.flag : 'muted'} role="status" style={{ margin: '6px 0' }}>{error || busy}</p>}
      {media.overlays}
      {slash && (
        <div className={d.slashMenu} style={{ left: slash.x, top: slash.y }} role="listbox" id={listId} aria-label="Insert a block">
          {matches.length === 0 ? <p className="muted" style={{ margin: 8 }}>Nothing matches “{slash.query}”</p> : matches.map((c, i) => (
            <div key={c.id} id={`${listId}-${c.id}`} role="option" aria-selected={i === active} className={i === active ? d.slashActive : ''}
              onMouseDown={(e) => { e.preventDefault(); choose(c); }} onMouseEnter={() => setActive(i)}>
              <strong>{c.label}</strong><span className="muted">{c.hint}</span>
            </div>
          ))}
        </div>
      )}
      {picking && (
        <PagePicker onClose={() => { setPicking(false); putRange(); }}
          onPick={(page) => {
            setPicking(false);
            putRange();
            html(`<a data-kb-page="${page.id}" href="/dashboard/docs/knowledge?page=${page.id}">${esc(page.title)}</a>&nbsp;`);
            changed();
          }} />
      )}
    </>
  );

  return {
    onInput,
    onKeyDown,
    onBlur: () => { keepRange(); setTimeout(() => setSlash(null), 150); },
    insertFiles,
    pickImage: () => { keepRange(); fileInput.current?.click(); },
    linkPage: () => { keepRange(); setPicking(true); },
    pickFile: media.pickFile, pickVideo: media.pickVideo, embedVideo: media.embedVideo,   // kb-media
    menuOpen: !!slash,
    activeId: slash && matches[active] ? `${listId}-${matches[active].id}` : undefined,
    overlays
  };
}

function PagePicker({ onPick, onClose }: { onPick: (page: { id: string; title: string }) => void; onClose: () => void }) {
  const [term, setTerm] = useState('');
  const [found, setFound] = useState<{ id: string; title: string; icon: string }[]>([]);
  const [active, setActive] = useState(0);

  useEffect(() => {
    let live = true;
    const timer = setTimeout(async () => {
      try {
        const like = term.trim().replace(/[%_\\,()]/g, ' ');
        const rows = await select<{ id: string; title: string; icon: string }>('kb_pages', 'id,title,icon', (q) => {
          const base = q.is('deleted_at', null).order('title').limit(8);
          return like ? base.ilike('title', `%${like}%`) : base;
        });
        if (live) { setFound(rows); setActive(0); }
      } catch {
        if (live) setFound([]);
      }
    }, 200);
    return () => { live = false; clearTimeout(timer); };
  }, [term]);

  return (
    <div className={d.pickerBackdrop} onMouseDown={onClose}>
      <div className={`card ${d.picker}`} role="dialog" aria-modal="true" aria-label="Link to a page" onMouseDown={(e) => e.stopPropagation()}>
        <label>Link to a page
          <input autoFocus value={term} placeholder="Search page titles" onChange={(e) => setTerm(e.target.value)}
            aria-controls="kb-page-picker" aria-activedescendant={found[active] ? `kb-pick-${found[active].id}` : undefined}
            onKeyDown={(e) => {
              if (e.key === 'Escape') { e.preventDefault(); onClose(); }
              else if (e.key === 'ArrowDown') { e.preventDefault(); setActive((i) => Math.min(i + 1, found.length - 1)); }
              else if (e.key === 'ArrowUp') { e.preventDefault(); setActive((i) => Math.max(i - 1, 0)); }
              else if (e.key === 'Enter') { e.preventDefault(); if (found[active]) onPick(found[active]); }
            }} />
        </label>
        <ul id="kb-page-picker" role="listbox" className={d.pickerList}>
          {found.length === 0 ? <li className="muted">No pages found</li> : found.map((p, i) => (
            <li key={p.id} id={`kb-pick-${p.id}`} role="option" aria-selected={i === active} className={i === active ? d.slashActive : ''}
              onMouseDown={(e) => { e.preventDefault(); onPick(p); }}>{p.icon} {p.title}</li>
          ))}
        </ul>
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button></div>
      </div>
    </div>
  );
}

// ---------- saved drafts ----------

export type DraftSnapshot = { title: string; icon: string; body_html: string };
type StoredDraft = DraftSnapshot & { updated_at: string };
const AUTOSAVE_MS = 1500;
const localKey = (key: string) => `kb-draft:${key}`;

function readLocal(key: string): StoredDraft | null {
  try {
    const raw = window.localStorage.getItem(localKey(key));
    return raw ? JSON.parse(raw) : null;
  } catch {
    return null;
  }
}

// Autosaves what is being written (server first, this browser as a fallback) and offers to bring back
// an earlier unsaved draft. `key` is the page id, or 'new' for a page not published yet.
export function useKbDraft(key: string, baseVersion: number | null, original: DraftSnapshot, snapshot: () => DraftSnapshot) {
  const [offer, setOffer] = useState<StoredDraft | null>(null);
  const [savedAt, setSavedAt] = useState<string>('');
  const timer = useRef<ReturnType<typeof setTimeout> | undefined>(undefined);
  const last = useRef(JSON.stringify(original));
  const clean = useRef('');
  const ready = useRef(false);

  useEffect(() => {
    let live = true;
    (async () => {
      const local = readLocal(key);
      let server: StoredDraft | null = null;
      try {
        server = await rpc<StoredDraft | null>('docs', 'kb_draft_get', { p_key: key });
      } catch {
        server = null;
      }
      const best = [server, local].filter(Boolean).sort((a, b) => (b!.updated_at > a!.updated_at ? 1 : -1))[0] || null;
      if (!live) return;
      // Compare in the editor's own cleaned form, so an untouched page never looks changed
      last.current = JSON.stringify(snapshot());
      clean.current = last.current;
      if (best && JSON.stringify({ title: best.title, icon: best.icon, body_html: best.body_html }) !== last.current) setOffer(best);
      ready.current = true;
    })();
    return () => { live = false; clearTimeout(timer.current); };
  }, [key]);

  const saveNow = useCallback(async () => {
    const snap = snapshot();
    const text = JSON.stringify(snap);
    if (text === last.current) return;
    last.current = text;
    const at = new Date().toISOString();
    try { window.localStorage.setItem(localKey(key), JSON.stringify({ ...snap, updated_at: at })); } catch { /* storage full or blocked */ }
    try {
      await rpc('docs', 'kb_draft_save', { p_key: key, p_title: snap.title, p_icon: snap.icon, p_body: snap.body_html, p_base_version: baseVersion });
    } catch {
      // Kept in this browser; the server copy is tried again on the next change
      last.current = '';
    }
    setSavedAt(at);
  }, [key, baseVersion, snapshot]);

  const changed = useCallback(() => {
    if (!ready.current) return;
    clearTimeout(timer.current);
    timer.current = setTimeout(saveNow, AUTOSAVE_MS);
  }, [saveNow]);

  const clear = useCallback(async () => {
    clearTimeout(timer.current);
    setOffer(null);
    try { window.localStorage.removeItem(localKey(key)); } catch { /* ignore */ }
    await rpc('docs', 'kb_draft_clear', { p_key: key }).catch(() => undefined);
  }, [key]);

  const status = savedAt ? `Draft saved ${ago(savedAt)}` : '';
  return { offer, dismissOffer: () => setOffer(null), changed, clear, status, isDirty: () => JSON.stringify(snapshot()) !== (clean.current || JSON.stringify(original)) };
}

export function DraftOffer({ when, onRestore, onDiscard }: { when: string; onRestore: () => void; onDiscard: () => void }) {
  return (
    <div className={d.quoteBar} role="status">
      <span>You have an unsaved draft from {new Date(when).toLocaleString()}.</span>
      <button type="button" className="small primary" onClick={onRestore}>Restore</button>
      <button type="button" className="small" onClick={onDiscard}>Discard</button>
    </div>
  );
}
