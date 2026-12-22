// Documents > Spreadsheets (migration 8980): every spreadsheet the person can open, in folders, with tags and by project.
import Link from 'next/link';
import { useRouter } from 'next/router';
import { DragEvent, FormEvent, useCallback, useEffect, useRef, useState } from 'react';
import AppShell from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import DocsNav from '@/components/DocsNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import SheetSettings from '@/components/sheets/SheetSettings';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { rpc } from '@/lib/db';
import { blankContent, byProject, bytesOf, folderTree, insideFolder, MAX_BYTES, packContent, sheetsIn, type Place, type SheetFolder, type SheetRow } from '@/lib/sheets';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/sheets.module.css';

type Data = { can_write: boolean; is_admin: boolean; folders: SheetFolder[]; sheets: SheetRow[] };
type Dragged = { kind: 'sheet' | 'folder'; id: string };
const PLACES: { value: Place; label: string }[] = [{ value: 'all', label: 'All spreadsheets' }, { value: 'mine', label: 'Mine' }, { value: 'shared', label: 'Shared with me' }, { value: 'bin', label: 'Bin' }];

export default function Sheets() {
  return <AppShell><SheetsApp /></AppShell>;
}

function SheetsApp() {
  const router = useRouter();
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [off, setOff] = useState(false);
  const [place, setPlace] = useState<Place>('all');
  const [q, setQ] = useState('');
  const [tag, setTag] = useState('');
  const [view, setView] = useState<'list' | 'project'>('list');
  const [folderForm, setFolderForm] = useState<{ id: string | null; name: string; parent_id: string | null } | null>(null);
  const [details, setDetails] = useState<{ id: string; name: string; folder_id: string; tags: string } | null>(null);
  const [settings, setSettings] = useState(false);
  const [over, setOver] = useState('');
  const dragged = useRef<Dragged | null>(null);
  const picker = useRef<HTMLInputElement>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<Data>('docs', 'sheet_list')); setError(''); } catch (err: any) { if (err?.status === 501) setOff(true); else setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const act = (fn: string, args: Record<string, unknown>, done?: string) => run(async () => {
    try { await rpc('docs', fn, args); if (done) toast.success(done); return true; } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); return false; } finally { await load(); }
  });
  const here = place.startsWith('folder:') ? place.slice(7) : null;
  const make = (name: string, content: unknown) => rpc<string>('docs', 'sheet_create', { p_name: name, p_folder: here, p_content: content }).then((id) => router.push(`/dashboard/docs/sheets/${id}`));
  const create = () => run(async () => { try { await make('Untitled spreadsheet', blankContent()); } catch (err: any) { toast.error('The spreadsheet wasn’t made', { detail: err.message }); } });
  const bring = (file?: File) => file && run(async () => {
    try {
      const { readExcel } = await import('@/lib/sheetExcel');
      const content = packContent(await readExcel(file));
      if (bytesOf(JSON.stringify(content)) > MAX_BYTES) throw new Error('That workbook is too big to edit here. Split it into smaller ones.');
      await make(file.name.replace(/\.(xlsx|csv)$/i, '').slice(0, 120) || 'Imported spreadsheet', content);
    } catch (err: any) { toast.error('That file wasn’t imported', { detail: err.message }); }
  });

  const head = (
    <>
      <DocsNav />
      <div className="page-head">
        <div><h1>Spreadsheets</h1><p className="muted">Work out costs and plans here, and keep them with the project, invoice or lead they belong to.</p></div>
        {data && (
          <div className={s.actions}>
            {data.is_admin && <button type="button" className="ghost" onClick={() => setSettings(true)}>Settings</button>}
            {data.can_write && (
              <>
                <input ref={picker} type="file" accept=".xlsx,.csv" hidden onChange={(e) => { bring(e.target.files?.[0]); e.target.value = ''; }} />
                <button type="button" disabled={busy} onClick={() => picker.current?.click()}>Import Excel</button>
                <button type="button" className="primary" disabled={busy} onClick={create}>New spreadsheet</button>
              </>
            )}
          </div>
        )}
      </div>
    </>
  );
  if (off) return <div className="stack">{head}<EmptyState icon="docs" title="Not switched on yet" line="Spreadsheets will appear here once they are switched on for your company." /></div>;
  if (!data) return <div className="stack">{head}{error ? <ErrorNotice message={error} onRetry={load} /> : <SkeletonTable rows={6} columns={4} />}</div>;

  const { folders, sheets, can_write: canWrite } = data;
  const tree = folderTree(folders);
  const shown = sheetsIn(sheets, folders, place, q, tag);
  const tags = Array.from(new Set(sheets.filter((x) => !x.deleted).flatMap((x) => x.tags))).sort();
  const folderOf = (id: string | null) => folders.find((f) => f.id === id);

  const drop = (target: string | null) => {
    const item = dragged.current;
    dragged.current = null; setOver('');
    if (!item || (item.kind === 'folder' && item.id === target)) return;
    if (item.kind === 'sheet') {
      if (sheets.find((x) => x.id === item.id)?.folder_id !== target) act('sheet_update', { p_sheet: item.id, p_data: { folder_id: target } });
    } else {
      const folder = folderOf(item.id);
      if (folder && folder.parent_id !== target) act('sheet_folder_save', { p_folder: folder.id, p_name: folder.name, p_parent: target });
    }
  };
  const target = (id: string | null) => (canWrite ? {
    onDragOver: (e: DragEvent) => { if (dragged.current) { e.preventDefault(); setOver(id || 'top'); } },
    onDragLeave: () => setOver(''),
    onDrop: (e: DragEvent) => { e.preventDefault(); drop(id); }
  } : {});
  const drag = (item: Dragged) => ({ draggable: canWrite, onDragStart: (e: DragEvent) => { dragged.current = item; e.dataTransfer.effectAllowed = 'move' as const; e.dataTransfer.setData('text/plain', item.id); }, onDragEnd: () => { dragged.current = null; setOver(''); } });

  const saveFolder = async (event: FormEvent) => {
    event.preventDefault();
    if (folderForm && await act('sheet_folder_save', { p_folder: folderForm.id, p_name: folderForm.name, p_parent: folderForm.parent_id })) setFolderForm(null);
  };
  const removeFolder = async (folder: SheetFolder) => {
    if (!(await confirmDialog(`Delete the folder “${folder.name}”?`, { detail: 'The spreadsheets and folders in it are kept and move up one level.', confirmLabel: 'Delete folder' }))) return;
    if (await act('sheet_folder_delete', { p_folder: folder.id })) { setFolderForm(null); setPlace('all'); }
  };
  const saveDetails = async (event: FormEvent) => {
    event.preventDefault();
    if (details && await act('sheet_update', { p_sheet: details.id, p_data: { name: details.name, folder_id: details.folder_id || null, tags: details.tags.split(',') } })) setDetails(null);
  };
  const erase = async (x: SheetRow) => {
    if (await confirmDialog(`Delete “${x.name}” for good?`, { detail: 'It can’t be brought back.', confirmLabel: 'Delete for good' })) act('sheet_bin', { p_sheet: x.id, p_action: 'erase' }, 'Deleted');
  };

  const table = (rows: SheetRow[]) => (
    <div className="card table-wrap"><table>
      <thead><tr><th>Name</th><th>Folder</th><th>Changed</th><th>Who can see it</th><th /></tr></thead>
      <tbody>{rows.map((x) => (
        <tr key={x.id} {...(x.right === 'edit' && !x.deleted ? drag({ kind: 'sheet', id: x.id }) : {})}>
          <td>
            <Link className={s.name} draggable={false} href={`/dashboard/docs/sheets/${x.id}`}>{x.name}</Link>
            {x.tags.length > 0 && <div className={s.tags}>{x.tags.map((t) => <button key={t} type="button" className="small" aria-pressed={tag === t} onClick={() => setTag(tag === t ? '' : t)}>{t}</button>)}</div>}
          </td>
          <td>{folderOf(x.folder_id)?.name || <span className="muted">None</span>}</td>
          <td>{new Date(x.updated_at).toLocaleDateString()}{x.updated_by && <div className="muted small">{x.updated_by}</div>}</td>
          <td>{x.company_access !== 'none' ? 'Everyone in the company' : x.shared ? 'People it is shared with' : x.mine ? 'Only you' : x.owner}{x.outside && <div className="muted small">Also shown outside the company</div>}</td>
          <td><div className={s.actions}>
            {x.deleted ? (
              <><button type="button" className="small" disabled={busy} onClick={() => act('sheet_bin', { p_sheet: x.id, p_action: 'restore' }, 'Restored')}>Restore</button>
                <button type="button" className="small danger" disabled={busy} onClick={() => erase(x)}>Delete for good</button></>
            ) : x.right === 'edit' && (
              <><button type="button" className="small ghost" onClick={() => setDetails({ id: x.id, name: x.name, folder_id: x.folder_id || '', tags: x.tags.join(', ') })}>Details</button>
                {(x.mine || data.is_admin) && <button type="button" className="small ghost" disabled={busy} aria-label={`Move ${x.name} to the bin`} onClick={() => act('sheet_bin', { p_sheet: x.id, p_action: 'bin' }, 'Moved to the bin')}>Bin</button>}</>
            )}
          </div></td>
        </tr>
      ))}</tbody>
    </table></div>
  );
  const placeRow = (value: Place, label: string) => (
    <div key={value} className={`${s.place} ${place === value ? s.on : ''} ${value === 'all' && over === 'top' ? s.over : ''}`} {...(value === 'all' ? target(null) : {})}>
      <button type="button" aria-pressed={place === value} onClick={() => setPlace(value)}>{label}</button>
    </div>
  );
  const parents = tree.filter((f) => !folderForm?.id || !insideFolder(folders, folderForm.id).has(f.id));

  return (
    <div className="stack">
      {head}
      <ErrorNotice message={error} onRetry={load} />
      <div className={s.split}>
        <nav className={s.rail} aria-label="Folders">
          {PLACES.map((p) => placeRow(p.value, p.label))}
          <div className={s.railHead}><span>Folders</span>{canWrite && <button type="button" className="icon-button" aria-label="New folder" onClick={() => setFolderForm({ id: null, name: '', parent_id: here })}><Icon name="plus" size={16} /></button>}</div>
          {tree.length === 0 && <p className="muted small" style={{ padding: '0 8px 8px', margin: 0 }}>No folders yet.</p>}
          {tree.map((f) => (
            <div key={f.id} className={`${s.place} ${place === `folder:${f.id}` ? s.on : ''} ${over === f.id ? s.over : ''}`} style={{ paddingLeft: f.depth * 14 }} {...target(f.id)} {...drag({ kind: 'folder', id: f.id })}>
              <button type="button" aria-pressed={place === `folder:${f.id}`} title={f.name} onClick={() => setPlace(`folder:${f.id}`)}>{f.name}</button>
              {canWrite && <button type="button" className="icon-button" aria-label={`Change folder ${f.name}`} onClick={() => setFolderForm({ id: f.id, name: f.name, parent_id: f.parent_id })}><Icon name="settings" size={14} /></button>}
            </div>
          ))}
        </nav>
        <div>
          <div className={s.tools}>
            <input type="search" aria-label="Search names and tags" placeholder="Search names and tags" value={q} onChange={(e) => setQ(e.target.value)} />
            {tags.length > 0 && <select aria-label="Tag" value={tag} onChange={(e) => setTag(e.target.value)} style={{ width: 'auto' }}><option value="">All tags</option>{tags.map((t) => <option key={t}>{t}</option>)}</select>}
            <Segmented label="Show as" size="sm" value={view} onChange={setView} options={[{ value: 'list', label: 'List' }, { value: 'project', label: 'By project' }]} />
          </div>
          {shown.length === 0 ? (
            <div className="card">{q || tag
              ? <EmptyState compact icon="search" title="Nothing matches" line="Try another word or tag." />
              : place === 'bin' ? <EmptyState compact icon="docs" title="The bin is empty" />
              : <EmptyState icon="docs" title="No spreadsheets here yet" line={canWrite ? 'Start with a blank one, or bring in an Excel file.' : 'Spreadsheets shared with you show up here.'} action={canWrite ? { label: 'New spreadsheet', onClick: create } : undefined} />}</div>
          ) : view === 'list' ? table(shown) : byProject(shown).map((g) => <section key={g.name}><h2 className={s.group}>{g.name}</h2>{table(g.sheets)}</section>)}
        </div>
      </div>

      {settings && <SheetSettings onClose={() => setSettings(false)} />}
      {folderForm && (
        <Modal title={folderForm.id ? 'Change folder' : 'New folder'} onClose={() => setFolderForm(null)}>
          <form className="stack" onSubmit={saveFolder}>
            <label>Name<input value={folderForm.name} required maxLength={80} autoFocus onChange={(e) => setFolderForm({ ...folderForm, name: e.target.value })} /></label>
            <label>Inside<select value={folderForm.parent_id || ''} onChange={(e) => setFolderForm({ ...folderForm, parent_id: e.target.value || null })}><option value="">Top level</option>{parents.map((f) => <option key={f.id} value={f.id}>{`${'  '.repeat(f.depth)}${f.name}`}</option>)}</select></label>
            <div className="row-actions">
              {folderForm.id && folderOf(folderForm.id)?.can_delete && <button type="button" className="danger" disabled={busy} onClick={() => removeFolder(folderOf(folderForm.id)!)}>Delete folder</button>}
              <button type="button" onClick={() => setFolderForm(null)}>Cancel</button><button className="primary" disabled={busy}>Save folder</button>
            </div>
          </form>
        </Modal>
      )}
      {details && (
        <Modal title="Spreadsheet details" onClose={() => setDetails(null)}>
          <form className="stack" onSubmit={saveDetails}>
            <label>Name<input value={details.name} required maxLength={120} autoFocus onChange={(e) => setDetails({ ...details, name: e.target.value })} /></label>
            <label>Folder<select value={details.folder_id} onChange={(e) => setDetails({ ...details, folder_id: e.target.value })}><option value="">None</option>{tree.map((f) => <option key={f.id} value={f.id}>{`${'  '.repeat(f.depth)}${f.name}`}</option>)}</select></label>
            <label>Tags<input value={details.tags} placeholder="budget, q1" onChange={(e) => setDetails({ ...details, tags: e.target.value })} /><span className="muted small">Put a comma between tags.</span></label>
            <div className="row-actions"><button type="button" onClick={() => setDetails(null)}>Cancel</button><button className="primary" disabled={busy}>Save details</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}
