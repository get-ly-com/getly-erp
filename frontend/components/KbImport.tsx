// Knowledge base import (Confluence-style): Word, Markdown, HTML, text, Notion export zip, Confluence space export zip.
// Read in the browser, previewed, then saved one page at a time through docs.kb_save (the same call the page editor
// uses), so revisions, roles and the 8470 save trigger all apply. Every body goes through cleanHtml first. No AI.
import { ChangeEvent, useMemo, useState } from 'react';
import Drawer from '@/components/Drawer';
import { DocsIcon, cleanHtml } from '@/components/DocsUi';
import type { Space } from '@/components/KbCollab';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { IMPORT_ACCEPT, ImportPage, MAX_BODY, MAX_PAGES, readImportFile } from '@/lib/kbImport';
import d from '@/styles/docs.module.css';

type PageOption = { id: string; title: string };
type Row = ImportPage & { include: boolean; status?: 'done' | 'failed'; error?: string; id?: string };

export default function KbImport({ open, pages, spaces, parentId, onClose, onDone }: {
  open: boolean; pages: PageOption[]; spaces: Space[]; parentId: string | null;
  onClose: () => void; onDone: (firstId: string | null) => void;
}) {
  const [rows, setRows] = useState<Row[]>([]);
  const [problems, setProblems] = useState<string[]>([]);
  const [reading, setReading] = useState(false);
  const [parent, setParent] = useState(parentId || '');
  const [space, setSpace] = useState('');
  const [preview, setPreview] = useState<string | null>(null);
  const [running, setRunning] = useState(false);
  const [progress, setProgress] = useState(0);

  const depth = useMemo(() => {
    const byKey = new Map(rows.map((r) => [r.key, r]));
    return (row: Row) => { let n = 0; let p = row.parent; while (p && byKey.has(p) && n < 8) { n += 1; p = byKey.get(p)!.parent; } return n; };
  }, [rows]);

  const reset = () => { setRows([]); setProblems([]); setPreview(null); setProgress(0); };
  const close = () => { if (running) return; reset(); onClose(); };

  const pick = async (e: ChangeEvent<HTMLInputElement>) => {
    const files = Array.from(e.target.files || []);
    e.target.value = '';
    if (!files.length) return;
    setReading(true);
    const found: Row[] = [];
    const bad: string[] = [];
    for (const file of files) {
      try {
        const list = await readImportFile(file);
        // Keys must be unique across files
        const prefix = files.length > 1 ? `${file.name}::` : '';
        list.forEach((p) => found.push({ ...p, key: prefix + p.key, parent: p.parent ? prefix + p.parent : null, html: cleanHtml(p.html), include: true }));
      } catch (err: any) {
        bad.push(err.message || `${file.name} could not be read.`);
      }
    }
    if (found.length + rows.length > MAX_PAGES) bad.push(`Only the first ${MAX_PAGES} pages are kept. Import the rest in another go.`);
    setRows((now) => [...now, ...found].slice(0, MAX_PAGES));
    setProblems(bad);
    setReading(false);
  };

  const update = (key: string, patch: Partial<Row>) => setRows((now) => now.map((r) => (r.key === key ? { ...r, ...patch } : r)));
  const chosen = rows.filter((r) => r.include && r.status !== 'done');

  const run = async () => {
    setRunning(true);
    setProgress(0);
    const ids = new Map<string, string>(rows.filter((r) => r.id).map((r) => [r.key, r.id!]));
    let first: string | null = null;
    let done = 0;
    let failed = 0;
    // Parents first: rows are already in tree order (a page comes before its sub-pages)
    for (const row of chosen) {
      const html = cleanHtml(row.html);
      const parentKey = row.parent && rows.some((r) => r.key === row.parent && r.include) ? row.parent : null;
      const parentDbId = parentKey ? ids.get(parentKey) : parent || null;
      if (parentKey && !parentDbId) { update(row.key, { status: 'failed', error: 'Its parent page did not import' }); failed += 1; continue; }
      try {
        if (html.length > MAX_BODY) throw new Error('Too long for one page. Split it and import the parts.');
        const saved = await rpc<{ id: string }>('docs', 'kb_save', {
          p_page: null,
          p_data: { title: row.title.trim().slice(0, 200) || 'Untitled', body_html: html, parent_id: parentDbId, icon: '' }
        });
        ids.set(row.key, saved.id);
        if (!parentDbId && space) await rpc('docs', 'kb_set_space', { p_page: saved.id, p_space: space }).catch(() => undefined);
        first = first || saved.id;
        update(row.key, { status: 'done', id: saved.id, error: undefined });
        done += 1;
      } catch (err: any) {
        update(row.key, { status: 'failed', error: err.message || 'Could not save' });
        failed += 1;
      }
      setProgress(done + failed);
    }
    setRunning(false);
    if (done) toast.success(`${done} ${done === 1 ? 'page' : 'pages'} imported${failed ? `, ${failed} not` : ''}`);
    else if (failed) toast.error('Nothing was imported. See the reasons in the list.');
    if (done && !failed) { reset(); onDone(first); }
    else if (done) onDone(null);
  };

  const shown = rows.find((r) => r.key === preview);

  return (
    <Drawer open={open} width={680} title="Import pages" onClose={close}
      subtitle="Word (.docx), Markdown, HTML or text files, a Notion export (.zip) or a Confluence space export (HTML .zip). You see every page before anything is saved."
      footer={rows.length > 0 ? (
        <div className={d.inlineActions}>
          <button type="button" className="primary" disabled={running || chosen.length === 0} onClick={run}>
            {running ? `Importing ${progress} of ${chosen.length}…` : `Import ${chosen.length} ${chosen.length === 1 ? 'page' : 'pages'}`}
          </button>
          <button type="button" disabled={running} onClick={reset}>Start again</button>
        </div>
      ) : undefined}>
      <div className="stack">
        <label>Files
          <input type="file" multiple accept={IMPORT_ACCEPT} onChange={pick} disabled={reading || running} />
        </label>
        <p className="muted" style={{ margin: 0 }}>
          Headings, bold, italic, lists, tables and links come across. Pictures and attachments don’t: add them to the page after.
          From Notion: Export → Markdown &amp; CSV (or HTML), include sub-pages. From Confluence: Space settings → Export space → HTML.
        </p>
        {reading && <p role="status">Reading files…</p>}
        {problems.length > 0 && <div className="notice" role="alert"><ul style={{ margin: 0 }}>{problems.map((p) => <li key={p}>{p}</li>)}</ul></div>}

        {rows.length > 0 && (
          <>
            <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: 10 }}>
              <label>Put the top pages inside
                <select value={parent} onChange={(e) => setParent(e.target.value)} disabled={running}>
                  <option value="">The top level</option>
                  {pages.map((p) => <option key={p.id} value={p.id}>{p.title}</option>)}
                </select>
              </label>
              {spaces.length > 0 && (
                <label>Space
                  <select value={space} onChange={(e) => setSpace(e.target.value)} disabled={running || !!parent}>
                    <option value="">{parent ? 'Same as the parent page' : 'No space'}</option>
                    {spaces.map((s) => <option key={s.id} value={s.id}>{s.icon} {s.name}</option>)}
                  </select>
                </label>
              )}
            </div>
            <ul className={d.versionList} aria-label="Pages to import">
              {rows.map((row) => (
                <li key={row.key} style={{ paddingLeft: depth(row) * 18 }}>
                  <input type="checkbox" aria-label={`Import ${row.title}`} checked={row.include} disabled={running || row.status === 'done'}
                    onChange={(e) => update(row.key, { include: e.target.checked })} />
                  <div className={d.nameStack} style={{ flex: 1, minWidth: 0 }}>
                    <input aria-label="Page title" value={row.title} maxLength={200} disabled={running || row.status === 'done'}
                      onChange={(e) => update(row.key, { title: e.target.value })} />
                    <span className="muted">{row.source}{row.html ? '' : ' · empty'}{row.status === 'done' ? ' · imported' : ''}{row.error ? ` · ${row.error}` : ''}</span>
                  </div>
                  <button type="button" className="small" onClick={() => setPreview(preview === row.key ? null : row.key)}>
                    <DocsIcon name="eye" size={14} /> {preview === row.key ? 'Hide' : 'Preview'}
                  </button>
                </li>
              ))}
            </ul>
            {shown && (
              <section className="card" aria-label={`Preview of ${shown.title}`}>
                <h3 style={{ marginTop: 0 }}>{shown.title}</h3>
                {shown.html.trim() ? <div className={d.prose} dangerouslySetInnerHTML={{ __html: cleanHtml(shown.html) }} /> : <p className="muted">This page is empty.</p>}
              </section>
            )}
          </>
        )}
      </div>
    </Drawer>
  );
}
