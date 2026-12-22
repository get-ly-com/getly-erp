import { useCallback, useEffect, useMemo, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import useSubmit from '@/lib/useSubmit';
import { call, many, when, type Restore } from './data';
import { listName } from './RunDrawer';
import Careful from './Careful';

type Table = { tbl: string; module: string; module_label: string; mode: string; rows: number; missing: number; changed: number; newer: number; goes_with: number; blocked: number; note: string | null };
type View = { id: string; files_missing: number | null; taken_at: string | null; tables: Table[] };
type Part = { module: string; label: string; missing: number; changed: number; newer: number; goesWith: number; stuck: string; tables: Table[] };

// Step 2: exactly what would change, part by part. The owner picks the parts and types the company name.
export default function RestoreReview({ restore, company, load }: { restore: Restore; company: string; load: () => void }) {
  const [view, setView] = useState<View | null>(null);
  const [error, setError] = useState('');
  const [picked, setPicked] = useState<Set<string>>(new Set());
  const [files, setFiles] = useState(false);
  const [typed, setTyped] = useState('');
  const { busy, run } = useSubmit();
  const rewind = restore.mode === 'rewind';

  const look = useCallback(() => {
    setError('');
    call<View>('restore_view', { p_restore: restore.id }).then((v) => { setView(v); setFiles(!!v.files_missing); }).catch((e) => setError(e.message));
  }, [restore.id]);
  useEffect(look, [look]);
  const parts = useMemo(() => {
    const by = new Map<string, Part>();
    for (const t of view?.tables || []) {
      if (t.mode === 'copy_only') continue;
      const p = by.get(t.module) || { module: t.module, label: t.module_label, missing: 0, changed: 0, newer: 0, goesWith: 0, stuck: '', tables: [] };
      const missing = Number(t.missing); const changed = rewind ? Number(t.changed) : 0; const newer = rewind ? Number(t.newer) : 0;
      if (missing + changed + newer === 0) continue;
      by.set(t.module, { ...p, missing: p.missing + missing, changed: p.changed + changed, newer: p.newer + newer, goesWith: p.goesWith + (rewind ? Number(t.goes_with) : 0), stuck: p.stuck || (rewind && Number(t.blocked) ? t.note || '' : ''), tables: [...p.tables, t] });
    }
    return [...by.values()].sort((a, b) => a.label.localeCompare(b.label));
  }, [view, rewind]);
  useEffect(() => { setPicked(new Set(parts.filter((p) => !p.stuck).map((p) => p.module))); }, [parts]);

  const chosen = parts.filter((p) => picked.has(p.module));
  const sum = (k: 'newer' | 'goesWith') => chosen.reduce((n, p) => n + p[k], 0);
  const act = (name: string, args: Record<string, unknown>, done: string) => run(async () => {
    try { await call(name, { p_restore: restore.id, ...args }); toast.success(done); load(); } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });
  const cancel = <button type="button" disabled={busy} onClick={() => act('restore_cancel', {}, 'Cancelled. Nothing was changed.')}>Cancel</button>;
  const toggle = (m: string) => setPicked((now) => { const next = new Set(now); if (!next.delete(m)) next.add(m); return next; });

  if (error) return <ErrorNotice title="The check didn’t load" message={error} onRetry={look} />;
  if (!view) return <SkeletonTable rows={5} columns={4} />;
  if (!parts.length && !view.files_missing) return (
    <section className="card stack"><h2>There is nothing to bring back</h2><p>{rewind ? 'Everything is the same as in that backup.' : 'Every record in that backup is still here.'}{!rewind && ' If records were changed rather than deleted, start again and choose “Go back to this backup”.'}</p><div className="form-actions">{cancel}</div></section>
  );
  return (
    <section className="card stack" aria-labelledby="r-review">
      <h2 id="r-review">What would change</h2>
      <p>Backup from {when(view.taken_at)}. {rewind ? 'The parts you tick go back to how they were then. Histories, signatures and filed tax documents stay as they are now.' : 'Only missing records are added.'} Parts that depend on each other, like customers and their invoices, are safest restored together.</p>
      {restore.error && <Careful>{restore.error}</Careful>}
      <div className="table-wrap"><table>
        <thead><tr><th>Part</th><th className="num">Bring back</th>{rewind && <><th className="num">Change back</th><th className="num">Remove (added since)</th></>}</tr></thead>
        <tbody>{parts.map((p) => (
          <tr key={p.module}>
            <td className="wrap"><label className="check"><input type="checkbox" checked={picked.has(p.module)} disabled={busy || !!p.stuck} onChange={() => toggle(p.module)} /> {p.label}</label>
              {p.stuck && <div className="small">This part can’t go back. {p.stuck}. “Bring back deleted records” still works.</div>}
              <details><summary className="muted small">{many(p.tables.length, 'list')}</summary>{p.tables.map((t) => (
                <div key={t.tbl} className="small">{listName(t.tbl)}: {Number(t.missing).toLocaleString()} missing{rewind ? `, ${Number(t.changed).toLocaleString()} changed, ${Number(t.newer).toLocaleString()} newer` : ''}{t.note ? `. ${t.note}` : ''}</div>
              ))}</details></td>
            <td className="num">{p.missing.toLocaleString()}</td>{rewind && <><td className="num">{p.changed.toLocaleString()}</td><td className="num">{p.newer.toLocaleString()}</td></>}
          </tr>
        ))}</tbody>
      </table></div>
      {!!view.files_missing && <label className="check"><input type="checkbox" checked={files} disabled={busy} onChange={(e) => setFiles(e.target.checked)} /> Bring back {many(view.files_missing, 'missing file')}. Files you have now are never replaced.</label>}
      <Careful>{rewind && sum('newer') > 0 ? `${many(sum('newer'), 'record')} added since the backup will be removed${sum('goesWith') ? `, along with ${many(sum('goesWith'), 'line')} of their history` : ''}. ` : ''}Records can be undone for 7 days. No emails or messages go out while this runs. Afterwards, look over recurring invoices and planned campaigns: some may be due again.</Careful>
      <label className="stack" style={{ gap: 4, maxWidth: 420 }}><span>Type <strong>{company}</strong> to confirm</span><input value={typed} autoComplete="off" disabled={busy} onChange={(e) => setTyped(e.target.value)} /></label>
      <div className="form-actions">{cancel}
        <button type="button" className="primary danger" disabled={busy || typed.trim().toLowerCase() !== company.trim().toLowerCase() || (!chosen.length && !files)}
          onClick={() => act('restore_confirm', { p_modules: chosen.map((p) => p.module), p_files: files, p_company: typed }, 'The restore has started')}>Restore now</button></div>
    </section>
  );
}
