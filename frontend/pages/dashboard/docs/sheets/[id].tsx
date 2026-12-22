// One spreadsheet, open for editing (migration 8980). It saves by itself a moment after each change. A save carries the
// version it started from, so work saved by somebody else in the meantime is never overwritten without asking.
import dynamic from 'next/dynamic';
import Head from 'next/head';
import { useRouter } from 'next/router';
import { useCallback, useEffect, useRef, useState } from 'react';
import AppShell from '@/components/AppShell';
import DocsNav from '@/components/DocsNav';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import { confirmDialog } from '@/components/ConfirmDialog';
import { finishTyping, isTyping } from '@/lib/sheetTyping';
import SheetShare from '@/components/sheets/SheetShare';
import { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { bytesOf, contentKey, MAX_BYTES, openContent, packContent, type SheetTab } from '@/lib/sheets';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/sheets.module.css';

const SheetEditor = dynamic(() => import('@/components/sheets/SheetEditor'), { ssr: false, loading: () => <div className="card" style={{ flex: 1 }}><SkeletonText lines={8} /></div> });

const SAVE_AFTER_MS = 1500;
const RETRY_MS = [10_000, 30_000, 120_000]; // waits longer each time a save fails
const LOOK_EVERY_MS = 30_000;

type Sheet = { id: string; name: string; content: unknown; version: number; right: 'view' | 'edit'; deleted: boolean; updated_by: string | null; updated_at: string };
type Saved = { ok: boolean; version: number; by?: string; at?: string };
type State = 'saved' | 'waiting' | 'saving' | 'failed' | 'clash';
type Version = { version: number; by: string | null; at: string };
const WORDS: Record<State, string> = { saved: 'Saved', waiting: 'Saving…', saving: 'Saving…', failed: 'Not saved yet', clash: 'Not saved' };

export default function SheetPage() {
  const { query } = useRouter();
  const id = typeof query.id === 'string' ? query.id : '';
  return <AppShell>{id && <OneSheet key={id} id={id} />}</AppShell>;
}

function OneSheet({ id }: { id: string }) {
  const router = useRouter();
  const [sheet, setSheet] = useState<Sheet | null>(null);
  const [round, setRound] = useState(0); // a new number draws the grid again from what was loaded
  const [error, setError] = useState('');
  const [name, setName] = useState('');
  const [state, setState] = useState<State>('saved');
  const [problem, setProblem] = useState('');
  const [clash, setClash] = useState<Saved | null>(null);
  const [share, setShare] = useState(false);
  const [versions, setVersions] = useState<Version[] | null>(null);
  const { busy, run } = useSubmit();
  const naming = useSubmit(); // its own, so a rename is never dropped while something else is running

  const version = useRef(0);
  const savedKey = useRef('');
  const latest = useRef<SheetTab[] | null>(null);   // what the grid holds now; null until it changes
  const stateNow = useRef<State>('saved');
  const timer = useRef<ReturnType<typeof setTimeout>>(undefined);
  const saving = useRef<Promise<void> | null>(null);
  const unanswered = useRef<{ packed: SheetTab[]; key: string } | null>(null); // a save that failed on the way: it may have got through
  const failures = useRef(0);
  const leave = useRef(false);
  const editing = useRef(false);
  const gone = useRef(false);
  const mark = useCallback((next: State) => { stateNow.current = next; if (!gone.current) setState(next); }, []);

  // quiet: a look for newer work in the background. It must never replace what somebody has started changing
  const load = useCallback(async (quiet?: boolean): Promise<boolean> => {
    try {
      const found = await rpc<Sheet>('docs', 'sheet_open', { p_sheet: id });
      if (gone.current || (quiet && (stateNow.current !== 'saved' || saving.current || isTyping()))) return false;
      clearTimeout(timer.current);
      version.current = found.version;
      savedKey.current = contentKey(packContent(openContent(found.content)));
      latest.current = null; unanswered.current = null; failures.current = 0;
      setSheet(found); setName(found.name); setClash(null); setProblem(''); setError(''); setRound((n) => n + 1);
      mark('saved');
      return true;
    } catch (err: any) { if (!gone.current && !quiet) setError(err.message); return false; }
  }, [id, mark]);

  // Saves whatever the grid holds. One save at a time; changes made during a save are picked up after it
  const save = useCallback(async (): Promise<void> => {
    clearTimeout(timer.current);
    if (saving.current) { await saving.current; if (stateNow.current === 'waiting') return save(); return; }
    if (!latest.current || stateNow.current === 'clash') return;
    // A save whose answer never came is sent again as it was, so the database can tell it already has it
    const again = unanswered.current;
    const packed = again ? again.packed : packContent(latest.current);
    const key = again ? again.key : contentKey(packed);
    if (!again && key === savedKey.current) { setProblem(''); mark('saved'); return; }
    if (bytesOf(key) > MAX_BYTES) { setProblem('This spreadsheet is over the 5 MB limit, so changes are not being saved. Move some of it to another spreadsheet.'); mark('failed'); return; }
    mark('saving');
    saving.current = (async () => {
      try {
        const out = await rpc<Saved>('docs', 'sheet_save', { p_sheet: id, p_base: version.current, p_content: packed });
        if (!out.ok) { mark('clash'); if (!gone.current) setClash(out); return; }
        version.current = out.version;
        savedKey.current = key; unanswered.current = null; failures.current = 0;
        if (!gone.current) setProblem('');
        if (stateNow.current === 'saving') mark(again && contentKey(packContent(latest.current!)) !== key ? 'waiting' : 'saved');
      } catch (err: any) {
        const dropped = /fetch|network|load failed|timed? ?out|connection/i.test(err.message || '');
        unanswered.current = dropped ? { packed, key } : null;
        mark('failed');
        if (!gone.current) {
          setProblem(dropped ? 'The connection dropped, so your last changes are not saved yet. Keep this page open.' : err.message);
          timer.current = setTimeout(() => { save(); }, RETRY_MS[Math.min(failures.current, RETRY_MS.length - 1)]);
          failures.current += 1;
        }
      }
    })();
    await saving.current;
    saving.current = null;
    if (stateNow.current === 'waiting' && !gone.current) timer.current = setTimeout(() => { save(); }, SAVE_AFTER_MS);
  }, [id, mark]);

  const changed = useCallback((tabs: SheetTab[], byPerson: boolean) => {
    // What the grid rearranges by itself on opening becomes the starting point
    if (!byPerson) { if (stateNow.current === 'saved') savedKey.current = contentKey(packContent(tabs)); return; }
    latest.current = tabs;
    if (stateNow.current === 'clash') return;
    // Clicking about counts as a change to the grid, but there is nothing to save
    if (stateNow.current === 'saved' && contentKey(packContent(tabs)) === savedKey.current) return;
    mark('waiting');
    clearTimeout(timer.current);
    timer.current = setTimeout(() => { save(); }, SAVE_AFTER_MS);
  }, [mark, save]);

  useEffect(() => { gone.current = false; load(); return () => { gone.current = true; clearTimeout(timer.current); }; }, [load]);

  // Puts half-typed text into its cell and saves everything. False when something could not be saved
  const settle = useCallback(async () => {
    await finishTyping();
    for (let i = 0; i < 5 && stateNow.current !== 'saved' && stateNow.current !== 'clash'; i += 1) { await save(); if (stateNow.current === 'failed') break; }
    return stateNow.current === 'saved';
  }, [save]);

  // Leaving with work not saved: stay until it is saved, and ask if it can't be
  useEffect(() => {
    const unsaved = () => stateNow.current !== 'saved' || (editing.current && isTyping());
    const closing = (event: BeforeUnloadEvent) => { if (unsaved()) { save(); event.preventDefault(); } };
    const leaving = (url: string) => {
      if (leave.current || !unsaved()) return;
      settle().then(async (ok) => {
        if (!ok && !(await confirmDialog('Leave without saving?', { detail: 'Your latest changes to this spreadsheet are not saved and will be lost.', confirmLabel: 'Leave without saving' }))) return;
        leave.current = true;
        router.push(url);
      });
      router.events.emit('routeChangeError', new Error('Saving first'), url, { shallow: false });
      throw Object.assign(new Error('Saving first'), { cancelled: true }); // the only way to hold a page change in this router
    };
    window.addEventListener('beforeunload', closing);
    router.events.on('routeChangeStart', leaving);
    return () => { window.removeEventListener('beforeunload', closing); router.events.off('routeChangeStart', leaving); };
  }, [router, save, settle]);

  // Somebody else saved while this one sat untouched: show their work
  useEffect(() => {
    const look = setInterval(async () => {
      if (document.hidden || stateNow.current !== 'saved' || isTyping()) return;
      try {
        const now = await rpc<{ version: number; by: string | null }>('docs', 'sheet_version', { p_sheet: id });
        if (!gone.current && now.version > version.current && await load(true)) toast.info(`${now.by || 'Someone'} changed this spreadsheet`, { detail: 'You are looking at the newest version.' });
      } catch { /* the next look, or the next save, says so if something is wrong */ }
    }, LOOK_EVERY_MS);
    return () => clearInterval(look);
  }, [id, load]);

  if (error) return <div className="stack"><DocsNav /><div className="card"><EmptyState icon="docs" title="This spreadsheet didn’t open" line={error} action={{ label: 'All spreadsheets', href: '/dashboard/docs/sheets' }} secondary={{ label: 'Try again', onClick: () => load() }} /></div></div>;
  if (!sheet) return <div className="stack"><DocsNav /><div className="card" role="status" aria-label="Loading"><SkeletonText lines={8} /></div></div>;

  const canEdit = editing.current = sheet.right === 'edit' && !sheet.deleted;
  const current = () => packContent(latest.current || openContent(sheet.content));
  const rename = () => {
    const next = name.trim();
    if (!next || next === sheet.name) { setName(sheet.name); return; }
    naming.run(async () => {
      try { await rpc('docs', 'sheet_update', { p_sheet: id, p_data: { name: next } }); setSheet((x) => (x ? { ...x, name: next } : x)); } catch (err: any) { setName(sheet.name); toast.error('The name wasn’t saved', { detail: err.message }); }
    });
  };
  const copyMine = () => run(async () => {
    await finishTyping();
    try {
      const copy = await rpc<string>('docs', 'sheet_create', { p_name: `${sheet.name} (my copy)`.slice(0, 120), p_folder: null, p_content: current() });
      mark('saved');
      await router.push(`/dashboard/docs/sheets/${copy}`);
    } catch (err: any) { toast.error('The copy wasn’t made', { detail: err.message }); }
  });
  const exportExcel = () => run(async () => {
    if (canEdit) await finishTyping();
    try { const { downloadExcel } = await import('@/lib/sheetExcel'); await downloadExcel(sheet.name, current()); } catch (err: any) { console.error('Excel export failed:', err); toast.error('The Excel file wasn’t made', { detail: 'Please try again.' }); }
  });
  const showVersions = () => run(async () => {
    if (!(await settle())) { toast.error('Save your changes first', { detail: 'Bringing back an earlier version replaces what is here.' }); return; }
    try { setVersions(await rpc<Version[]>('docs', 'sheet_versions_list', { p_sheet: id })); } catch (err: any) { toast.error('Earlier versions didn’t load', { detail: err.message }); }
  });
  const restore = (v: Version) => run(async () => {
    if (!(await settle())) { setVersions(null); toast.error('Save your changes first', { detail: 'Bringing back an earlier version replaces what is here.' }); return; }
    try { await rpc('docs', 'sheet_version_restore', { p_sheet: id, p_version: v.version }); setVersions(null); await load(); toast.success('Earlier version restored', { detail: 'What it replaced is kept in the list too.' }); } catch (err: any) { toast.error('That version wasn’t restored', { detail: err.message }); }
  });

  return (
    <div className={s.editor}>
      <Head><title>{`${sheet.name} · Spreadsheets`}</title></Head>
      <div className={s.bar}>
        <button type="button" className="ghost" onClick={() => router.push('/dashboard/docs/sheets')}>All spreadsheets</button>
        <input className={s.title} aria-label="Name" value={name} maxLength={120} readOnly={!canEdit} onChange={(e) => setName(e.target.value)} onBlur={rename} onKeyDown={(e) => { if (e.key === 'Enter') e.currentTarget.blur(); }} />
        <span className={s.state} role="status">{canEdit ? WORDS[state] : sheet.deleted ? 'In the bin' : 'View only'}</span>
        {canEdit && <button type="button" className="ghost" disabled={busy} onClick={showVersions}>Earlier versions</button>}
        <button type="button" disabled={busy} onClick={exportExcel}>Export to Excel</button>
        {!sheet.deleted && <button type="button" className="primary" onClick={() => setShare(true)}>Share and relate</button>}
      </div>
      {clash && (
        <div className={s.notice} role="alert">
          <span><strong>{clash.by || 'Someone'} saved this spreadsheet while you were working on it.</strong> Your latest changes are not saved. Keep them as a separate copy, or drop them and carry on from the newest version.</span>
          <button type="button" className="primary" disabled={busy} onClick={copyMine}>Keep mine as a copy</button>
          <button type="button" disabled={busy} onClick={() => load()}>Drop mine and load theirs</button>
        </div>
      )}
      {problem && !clash && <div className={s.notice} role="alert"><span>{problem}</span><button type="button" onClick={() => save()}>Save again</button></div>}
      <SheetEditor key={round} content={sheet.content} editable={canEdit} onChange={canEdit ? changed : undefined} />

      <SheetShare id={id} name={sheet.name} canEdit={canEdit} open={share} onClose={() => setShare(false)} />
      <Drawer open={Boolean(versions)} title="Earlier versions" subtitle="The last 30 are kept" onClose={() => setVersions(null)}>
        {versions?.length === 0 && <p className="muted">No earlier versions yet.</p>}
        {versions?.map((v) => <div key={v.version} className={s.line}><span>{new Date(v.at).toLocaleString()}<span className="muted small"> · {v.by || 'Someone'}’s work, version {v.version}</span></span><button type="button" className="small" disabled={busy} onClick={() => restore(v)}>Restore</button></div>)}
      </Drawer>
    </div>
  );
}
