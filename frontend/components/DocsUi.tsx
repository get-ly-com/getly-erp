import { CSSProperties } from 'react';
import { useAccount } from '@/components/AppShell';
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import d from '@/styles/docs.module.css';
import { cleanEmbedNode } from '@/components/KbEmbeds';
import { kbMediaAttrs, kbMediaContent } from '@/components/KbMediaClean';   // kb-media

// Shared by the Documents pages: a few extra icons, the words for each status, file helpers,
// the upload flow and a small HTML cleaner for knowledge base pages.

export const BUCKET = 'docs-files';

// Who may change things here. The database lets owners, admins and accountants edit files,
// and owners and admins manage workspaces.
export function useDocsAccess() {
  const account = useAccount();
  const role = account?.role || '';
  return {
    role,
    canEdit: ['owner', 'admin', 'accountant'].includes(role),
    isManager: ['owner', 'admin'].includes(role)
  };
}

// ---------- Icons the shared set does not have (same 24 grid, stroke style) ----------

const PATHS: Record<string, string> = {
  folder: 'M3 6.5A1.5 1.5 0 0 1 4.5 5H9l2 2.5h8.5A1.5 1.5 0 0 1 21 9v9.5a1.5 1.5 0 0 1-1.5 1.5h-15A1.5 1.5 0 0 1 3 18.5z',
  'folder-plus': 'M3 6.5A1.5 1.5 0 0 1 4.5 5H9l2 2.5h8.5A1.5 1.5 0 0 1 21 9v9.5a1.5 1.5 0 0 1-1.5 1.5h-15A1.5 1.5 0 0 1 3 18.5zM12 11v6M9 14h6',
  file: 'M14 3H7a1.5 1.5 0 0 0-1.5 1.5v15A1.5 1.5 0 0 0 7 21h10a1.5 1.5 0 0 0 1.5-1.5V7.5zM14 3v4.5h4.5M9 13h6M9 17h4',
  upload: 'M12 16V4M7 9l5-5 5 5M4 16v3a1.5 1.5 0 0 0 1.5 1.5h13A1.5 1.5 0 0 0 20 19v-3',
  download: 'M12 4v12M7 11l5 5 5-5M4 16v3a1.5 1.5 0 0 0 1.5 1.5h13A1.5 1.5 0 0 0 20 19v-3',
  trash: 'M4 7h16M10 11v6M14 11v6M5.5 7l1 12.5A1.5 1.5 0 0 0 8 21h8a1.5 1.5 0 0 0 1.5-1.5l1-12.5M9 7V4.5A1.5 1.5 0 0 1 10.5 3h3A1.5 1.5 0 0 1 15 4.5V7',
  restore: 'M4 12a8 8 0 1 0 2.3-5.7M4 4v4h4',
  pen: 'M4 20h4L19 9a2.8 2.8 0 0 0-4-4L4 16zM13.5 6.5l4 4',
  sign: 'M3 17c3-1 4.5-7 6.5-7s0 6 2 6 2.5-3 4-3 1.5 2 3 2M3 21h18',
  book: 'M4 5.5A2.5 2.5 0 0 1 6.5 3H20v15H6.5A2.5 2.5 0 0 0 4 20.5zM4 20.5A2.5 2.5 0 0 0 6.5 23H20v-5M8 7h8M8 11h6',
  history: 'M3 12a9 9 0 1 0 3-6.7M3 4v4h4M12 7.5V12l3 2',
  lock: 'M6 11h12a1 1 0 0 1 1 1v8a1 1 0 0 1-1 1H6a1 1 0 0 1-1-1v-8a1 1 0 0 1 1-1zM8 11V7.5a4 4 0 0 1 8 0V11',
  send: 'M21 3L10 14M21 3l-7 18-4-7-7-4z',
  layers: 'M12 3l9 5-9 5-9-5zM3 13l9 5 9-5M3 17.5l9 5 9-5',
  link: 'M10 14a4.5 4.5 0 0 0 6.4 0l3-3a4.5 4.5 0 0 0-6.4-6.4l-1 1M14 10a4.5 4.5 0 0 0-6.4 0l-3 3a4.5 4.5 0 0 0 6.4 6.4l1-1'
};

export function DocsIcon({ name, size = 18, style }: { name: string; size?: number; style?: CSSProperties }) {
  return (
    <svg width={size} height={size} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth={1.75}
      strokeLinecap="round" strokeLinejoin="round" style={style} aria-hidden="true" focusable="false">
      <path d={PATHS[name] || PATHS.file} />
    </svg>
  );
}

// ---------- Words ----------

export const REQUEST_STATUS: Record<string, [string, string]> = {
  open: ['open', 'Waiting'],
  done: ['done', 'Received'],
  cancelled: ['cancelled', 'Cancelled']
};

export const SIGN_STATUS: Record<string, [string, string]> = {
  draft: ['new', 'Draft'],
  sent: ['waiting', 'Waiting for signatures'],
  completed: ['completed', 'Signed'],
  declined: ['declined', 'Declined'],
  cancelled: ['cancelled', 'Cancelled']
};

export const SIGNER_STATUS: Record<string, [string, string]> = {
  waiting: ['', 'Waiting their turn'],
  ready: ['sent', 'Needs to sign'],
  signed: ['done', 'Signed'],
  declined: ['declined', 'Declined']
};

export const ROLE_LABELS: Record<string, string> = { admin: 'Admins', accountant: 'Accountants', viewer: 'Viewers' };
export const EDIT_ROLES = ['admin', 'accountant', 'viewer'];

export function Pill({ map, status }: { map: Record<string, [string, string]>; status: string }) {
  const [tone, label] = map[status] || ['', status];
  return <span className={`badge ${tone}`}>{label}</span>;
}

// Who can see a workspace, page or file, in plain words
export const audience = (roles?: string[] | null) =>
  !roles || roles.length === 0 ? 'Everyone in the company' : `Owners and ${roles.map((role) => ROLE_LABELS[role] || role).join(', ').toLowerCase()}`;

// ---------- Files ----------

export const formatBytes = (value: number | string | null | undefined) => {
  const bytes = Number(value || 0);
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(bytes < 10240 ? 1 : 0)} KB`;
  return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
};

// A short label and a tint for each kind of file
export function fileKind(name: string, mime?: string | null): { label: string; tone: string } {
  const ext = (name.split('.').pop() || '').toLowerCase();
  const type = mime || '';
  if (type === 'application/pdf' || ext === 'pdf') return { label: 'PDF', tone: 'var(--danger)' };
  if (type.startsWith('image/')) return { label: 'IMG', tone: 'var(--stage-3)' };
  if (['xls', 'xlsx', 'csv', 'ods'].includes(ext) || type.includes('spreadsheet') || type === 'text/csv') return { label: ext.toUpperCase() || 'XLS', tone: 'var(--good)' };
  if (['doc', 'docx', 'odt', 'rtf'].includes(ext) || type.includes('word')) return { label: 'DOC', tone: 'var(--accent)' };
  if (['ppt', 'pptx', 'key'].includes(ext) || type.includes('presentation')) return { label: 'PPT', tone: 'var(--warn)' };
  if (['zip', 'rar', '7z'].includes(ext)) return { label: 'ZIP', tone: 'var(--faint)' };
  if (type.startsWith('text/') || ['txt', 'md'].includes(ext)) return { label: 'TXT', tone: 'var(--stage-2)' };
  return { label: (ext || 'FILE').slice(0, 4).toUpperCase(), tone: 'var(--stage-1)' };
}

export function FileBadge({ name, mime, folder }: { name: string; mime?: string | null; folder?: boolean }) {
  if (folder) {
    return <span className={d.fileBadge} style={{ ['--tone' as any]: 'var(--warn)' }}><DocsIcon name="folder" size={16} /></span>;
  }
  const kind = fileKind(name, mime);
  return <span className={d.fileBadge} style={{ ['--tone' as any]: kind.tone }} aria-hidden="true">{kind.label}</span>;
}

// Opens a stored file in a new tab, or saves it when download is true
export async function openFile(path: string, name?: string, download = false) {
  const { data, error } = await getSupabase().storage.from(BUCKET).createSignedUrl(path, 120, download ? { download: name || true } : undefined);
  if (error || !data?.signedUrl) throw new Error('That file could not be opened. Please try again.');
  window.open(data.signedUrl, '_blank', 'noopener');
}

const hex = (buffer: ArrayBuffer) => Array.from(new Uint8Array(buffer)).map((b) => b.toString(16).padStart(2, '0')).join('');
const TEXT_LIKE = /\.(txt|md|csv|json|xml|html?|log)$/i;

// Upload one file: reserve a place, send the bytes to storage, then file it in Documents.
// Pass document_id to add a new version, or request_id to answer a file request.
export async function uploadFile(file: File, place: {
  workspace_id?: string | null; folder_id?: string | null; document_id?: string | null; request_id?: string | null;
  tags?: string[]; note?: string; name?: string;
}) {
  if (file.size > 20 * 1024 * 1024) throw new Error(`${file.name} is over 20 MB`);
  const start = await rpc<{ upload_id: string; path: string }>('docs', 'upload_start', {
    p_name: (place.name || file.name).slice(0, 200), p_size: file.size, p_request: place.request_id || null
  });
  const { error } = await getSupabase().storage.from(BUCKET).upload(start.path, file, {
    contentType: file.type || 'application/octet-stream', upsert: false
  });
  if (error) throw new Error(`${file.name} didn’t upload. ${error.message}`);
  let sha = '';
  try {
    sha = hex(await crypto.subtle.digest('SHA-256', await file.arrayBuffer()));
  } catch {
    sha = '';
  }
  const doc = await rpc<any>('docs', 'upload_finish', {
    p_upload: start.upload_id,
    p_data: {
      name: place.name || file.name,
      workspace_id: place.workspace_id || null,
      folder_id: place.folder_id || null,
      document_id: place.document_id || null,
      request_id: place.request_id || null,
      tags: place.tags || [],
      note: place.note || '',
      sha256: sha
    }
  });
  // Plain text files can be searched by what is inside them
  if ((file.type.startsWith('text/') || TEXT_LIKE.test(file.name)) && file.size < 2 * 1024 * 1024 && doc?.id) {
    try {
      await rpc('docs', 'document_set_text', { p_document: doc.id, p_version: doc.version, p_text: await file.text() });
    } catch {
      // Search by content is a nice extra; the file is saved either way
    }
  }
  return doc;
}

// Reads a table with only the columns asked for (rows() in lib/db reads every column,
// and documents carry their full text)
export async function select<T = any>(table: string, columns: string, build?: (query: any) => any): Promise<T[]> {
  const base = getSupabase().schema('docs').from(table).select(columns).eq('tenant_id', await currentTenantId());
  const { data, error } = await (build ? build(base) : base);
  if (error) throw new Error(error.message || 'That didn’t load. Please try again.');
  return (data || []) as T[];
}

export const DOC_COLUMNS = 'id,name,workspace_id,folder_id,mime_type,size_bytes,version,storage_path,tags,roles,source,created_by,created_at,updated_at,deleted_at,text_read_at';

// ---------- Knowledge base HTML ----------

const ALLOWED = new Set(['P', 'BR', 'B', 'STRONG', 'I', 'EM', 'U', 'S', 'H2', 'H3', 'H4', 'UL', 'OL', 'LI', 'BLOCKQUOTE', 'A', 'CODE', 'PRE', 'HR',
  'TABLE', 'THEAD', 'TBODY', 'TR', 'TH', 'TD', 'DIV', 'SPAN', 'IMG', 'DETAILS', 'SUMMARY', 'TIME',
  'FIGURE', 'FIGCAPTION']);   // kb-media: picture with caption
const DROP = new Set(['SCRIPT', 'STYLE', 'IFRAME', 'OBJECT', 'EMBED', 'FORM', 'INPUT', 'BUTTON', 'TEXTAREA', 'SELECT', 'SVG', 'MATH', 'LINK', 'META', 'TEMPLATE']);

// ---- kb editor blocks (8472): the only data attributes a page may keep, each checked against a fixed shape ----
const KB_UUID = /^[0-9a-f-]{36}$/;
const KB_IMAGE = /^[0-9a-f-]{36}\/[0-9a-f-]{36}\.(png|jpe?g|gif|webp)$/;
const KB_PANELS = ['info', 'note', 'warning', 'success'];
const KB_STATUS = ['grey', 'blue', 'green', 'yellow', 'red', 'purple'];
function kbBlockAttrs(el: Element): Record<string, string> {
  const out: Record<string, string> = {};
  const get = (name: string) => (el.getAttribute(name) || '').trim();
  if (el.tagName === 'IMG' && KB_IMAGE.test(get('data-kb-image'))) {
    out['data-kb-image'] = get('data-kb-image');
    out.alt = get('alt').slice(0, 200);
  }
  if (el.tagName === 'DIV' && KB_PANELS.includes(get('data-kb-panel'))) out['data-kb-panel'] = get('data-kb-panel');
  if (el.tagName === 'DIV' && get('data-kb-toc') === '1') out['data-kb-toc'] = '1';
  if (el.tagName === 'SPAN' && KB_STATUS.includes(get('data-kb-status'))) out['data-kb-status'] = get('data-kb-status');
  if (el.tagName === 'A' && KB_UUID.test(get('data-kb-page'))) out['data-kb-page'] = get('data-kb-page');
  if (el.tagName === 'TIME' && /^\d{4}-\d{2}-\d{2}$/.test(get('datetime'))) out.datetime = get('datetime');
  return out;
}
// ---- end kb editor blocks ----

// Keeps simple formatting only. Every attribute goes except a safe link address, so a page
// written by one person can never run code in another person's browser.
export function cleanHtml(html: string): string {
  if (typeof window === 'undefined' || !html) return '';
  const doc = new DOMParser().parseFromString(`<div>${html}</div>`, 'text/html');
  const walk = (node: Element) => {
    Array.from(node.children).forEach((child) => {
      if (DROP.has(child.tagName)) {
        child.remove();
        return;
      }
      // kb-embeds: a checked ERP embed placeholder keeps its data attributes (see KbEmbeds.tsx)
      if (cleanEmbedNode(child)) return;
      walk(child);
      if (!ALLOWED.has(child.tagName)) {
        child.replaceWith(...Array.from(child.childNodes));
        return;
      }
      const href = child.tagName === 'A' ? (child.getAttribute('href') || '').trim() : '';
      const keep = { ...kbBlockAttrs(child), ...kbMediaAttrs(child) };   // kb-media
      Array.from(child.attributes).forEach((attr) => child.removeAttribute(attr.name));
      if (child.tagName === 'IMG' && !keep['data-kb-image']) {
        child.remove();
        return;
      }
      Object.entries(keep).forEach(([name, value]) => child.setAttribute(name, value));
      kbMediaContent(child, keep);   // kb-media
      if (child.tagName === 'A' && keep['data-kb-page']) {
        child.setAttribute('href', `/dashboard/docs/knowledge?page=${keep['data-kb-page']}`);
      } else if (child.tagName === 'A') {
        if (/^(https?:|mailto:|\/(?!\/)|#)/i.test(href)) {
          child.setAttribute('href', href);
          child.setAttribute('target', '_blank');
          child.setAttribute('rel', 'noopener noreferrer');
        }
      }
    });
  };
  const root = doc.body.firstElementChild as Element;
  walk(root);
  return root.innerHTML;
}

export const plainText = (html: string) => (typeof window === 'undefined' ? '' : new DOMParser().parseFromString(html || '', 'text/html').body.textContent || '');

// "3 days ago", or the date for anything older than a week
export const ago = (value?: string | null) => {
  if (!value) return '—';
  const diff = Date.now() - new Date(value).getTime();
  const mins = Math.round(diff / 60000);
  if (mins < 1) return 'just now';
  if (mins < 60) return `${mins} min ago`;
  const hours = Math.round(mins / 60);
  if (hours < 24) return `${hours} h ago`;
  const days = Math.round(hours / 24);
  if (days < 7) return `${days} day${days === 1 ? '' : 's'} ago`;
  return new Date(value).toLocaleDateString();
};
