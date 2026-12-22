// Spreadsheets (migration 8980): the parts with no screen in them. Content is the editor's own format, a list of
// sheets that each hold a sparse list of cells.

export type SheetCell = { r: number; c: number; v: any };
export type SheetTab = { name: string; id?: string; order?: number; status?: number; hide?: number; data?: any[][]; celldata?: SheetCell[]; config?: any; hyperlink?: any; [key: string]: any };
export type SheetRow = {
  id: string; name: string; folder_id: string | null; tags: string[]; right: 'view' | 'edit'; mine: boolean; owner: string | null;
  updated_at: string; updated_by: string | null; company_access: 'none' | 'view' | 'edit'; deleted: boolean; shared: boolean; outside: boolean;
  projects: { id: string; name: string }[];
};
export type SheetFolder = { id: string; parent_id: string | null; name: string; can_delete: boolean };

export const LINK_KINDS = [
  { kind: 'contract', label: 'Contract' }, { kind: 'proposal', label: 'Quote' }, { kind: 'estimate', label: 'Estimate' }, { kind: 'project', label: 'Project' },
  { kind: 'invoice', label: 'Invoice' }, { kind: 'expense', label: 'Expense' }, { kind: 'lead', label: 'Lead' }
] as const;
export type LinkKind = (typeof LINK_KINDS)[number]['kind'];

export const MAX_BYTES = 5 * 1024 * 1024;
export const MAX_CELLS = 2_000_000; // rows times columns, all sheets together: the editor draws every one
export const MAX_FILE_BYTES = 10 * 1024 * 1024;

export const blankContent = (): SheetTab[] => [{ name: 'Sheet1', id: 'sheet1', order: 0, status: 1, row: 84, column: 26, celldata: [], config: {} }];

// Left out of what is saved: the cell grid (saved as a sparse list instead) and what one person has selected
const VOLATILE = ['data', 'luckysheet_select_save', 'luckysheet_selection_range', 'status', 'scrollLeft', 'scrollTop', 'visibledatarow', 'visibledatacolumn', 'ch_width', 'rh_height'];

// Dragging a sheet's tab changes only its order number, not its place in the list
const inOrder = (tabs: SheetTab[]) => tabs.map((tab, i) => ({ tab, at: typeof tab.order === 'number' ? tab.order : i })).sort((a, b) => a.at - b.at).map((x) => x.tab);

// What the editor holds, ready to save. Cells always come last, so the same content always gives the same text
export function packContent(tabs: SheetTab[]): SheetTab[] {
  return inOrder(tabs).map((tab, order) => {
    const cells: SheetCell[] = [];
    if (Array.isArray(tab.data)) tab.data.forEach((row, r) => row?.forEach((v, c) => { if (v !== null && v !== undefined) cells.push({ r, c, v }); }));
    const kept = Object.fromEntries(Object.entries(tab).filter(([key, value]) => !VOLATILE.includes(key) && key !== 'celldata' && value !== undefined));
    const size = Array.isArray(tab.data) && tab.data.length ? { row: tab.data.length, column: tab.data[0]?.length || 0 } : {};
    return { ...kept, ...size, name: tab.name, order, celldata: Array.isArray(tab.data) ? cells : tab.celldata || [] };
  });
}

const whole = (value: unknown, min: number, max: number, or: number) => (Number.isInteger(value) && (value as number) >= min && (value as number) <= max ? (value as number) : or);

export const cellsIn = (tabs: SheetTab[]) => tabs.reduce((n, tab) => n + (tab.row || 0) * (tab.column || 0), 0);

// What was saved or imported, ready for the editor: every sheet has a name, its own id and sane cells, one is open
export function openContent(content: unknown): SheetTab[] {
  const tabs = inOrder((Array.isArray(content) ? content : []).filter((t) => t && typeof t === 'object') as SheetTab[]);
  if (!tabs.length) return blankContent();
  const ids = new Set<string>();
  const out = tabs.map((tab, i) => {
    const cells = (Array.isArray(tab.celldata) ? tab.celldata : []).filter((x) => x && Number.isInteger(x.r) && Number.isInteger(x.c) && x.r >= 0 && x.c >= 0 && x.r < 100000 && x.c < 1000);
    const links = tab.hyperlink && typeof tab.hyperlink === 'object' ? tab.hyperlink : {};
    let id = typeof tab.id === 'string' && tab.id && !ids.has(tab.id) ? tab.id : `sheet${i + 1}`;
    while (ids.has(id)) id = `${id}x`;
    ids.add(id);
    const lastRow = cells.reduce((n, x) => Math.max(n, x.r + 1), 0);
    const lastColumn = cells.reduce((n, x) => Math.max(n, x.c + 1), 0);
    const { data: _grid, status: _status, ...rest } = tab;
    return {
      ...rest, id, name: String(tab.name || `Sheet${i + 1}`), order: i, hide: tab.hide ? 1 : 0, celldata: cells,
      config: tab.config && typeof tab.config === 'object' ? tab.config : {}, hyperlink: links,
      row: Math.max(whole(tab.row, 1, 100000, 84), lastRow), column: Math.max(whole(tab.column, 1, 1000, 26), lastColumn)
    } as SheetTab;
  });
  // The database refuses to save more than this; here it stops such content from freezing the browser
  if (cellsIn(out) > MAX_CELLS) throw new Error('This spreadsheet has too many rows and columns to open here.');
  const first = Math.max(out.findIndex((t) => !t.hide), 0);
  return out.map((tab, i) => ({ ...tab, luckysheet_select_save: [{ row: [0, 0], column: [0, 0] }], status: i === first ? 1 : 0, ...(i === first ? { hide: 0 } : {}) }));
}

export const contentKey = (packed: SheetTab[]) => JSON.stringify(packed);
export const bytesOf = (text: string) => new TextEncoder().encode(text).length;

// Folders in order, each with how deep it sits. A folder whose parent is missing is shown at the top
export function folderTree(folders: SheetFolder[]): (SheetFolder & { depth: number })[] {
  const known = new Set(folders.map((f) => f.id));
  const out: (SheetFolder & { depth: number })[] = [];
  const walk = (parent: string | null, depth: number) => folders
    .filter((f) => (f.parent_id && known.has(f.parent_id) ? f.parent_id : null) === parent)
    .forEach((f) => { if (depth < 20) { out.push({ ...f, depth }); walk(f.id, depth + 1); } });
  walk(null, 0);
  return out;
}

// The folder and everything inside it
export function insideFolder(folders: SheetFolder[], id: string): Set<string> {
  const tree = folderTree(folders);
  const at = tree.findIndex((f) => f.id === id);
  if (at < 0) return new Set([id]);
  const end = tree.findIndex((f, i) => i > at && f.depth <= tree[at].depth);
  return new Set(tree.slice(at, end < 0 ? undefined : end).map((f) => f.id));
}

export type Place = 'all' | 'mine' | 'shared' | 'bin' | `folder:${string}`;
export function sheetsIn(sheets: SheetRow[], folders: SheetFolder[], place: Place, query = '', tag = ''): SheetRow[] {
  const words = query.trim().toLowerCase().split(/\s+/).filter(Boolean);
  const inside = place.startsWith('folder:') ? insideFolder(folders, place.slice(7)) : null;
  return sheets.filter((s) => {
    if (s.deleted !== (place === 'bin')) return false;
    if (place === 'mine' && !s.mine) return false;
    if (place === 'shared' && s.mine) return false;
    if (inside && !(s.folder_id && inside.has(s.folder_id))) return false;
    if (tag && !s.tags.includes(tag)) return false;
    const text = `${s.name} ${s.tags.join(' ')}`.toLowerCase();
    return words.every((w) => text.includes(w));
  });
}

// One group per project, by name, with "No project" last. A spreadsheet on two projects is in both
export function byProject(sheets: SheetRow[]): { name: string; sheets: SheetRow[] }[] {
  const groups = new Map<string, { name: string; sheets: SheetRow[] }>();
  sheets.forEach((s) => s.projects.forEach((p) => {
    const group = groups.get(p.id) || { name: p.name.replace(/^Project · /, ''), sheets: [] };
    groups.set(p.id, { ...group, sheets: [...group.sheets, s] });
  }));
  const none = sheets.filter((s) => !s.projects.length);
  return [...Array.from(groups.values()).sort((a, b) => a.name.localeCompare(b.name)), ...(none.length ? [{ name: 'No project', sheets: none }] : [])];
}

const attr = (text: string) => text.replace(/&/g, '&amp;').replace(/"/g, '&quot;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
export const embedCode = (origin: string, token: string, name: string) =>
  `<iframe src="${attr(`${origin}/sheet/${token}`)}" title="${attr(name)}" width="100%" height="480" style="border:1px solid #d0d5dd;border-radius:8px" loading="lazy"></iframe>`;

export const fileName = (name: string) => (name.replace(/[\\/:*?"<>|\u0000-\u001f]+/g, ' ').replace(/\s+/g, ' ').trim() || 'Spreadsheet').slice(0, 100);
