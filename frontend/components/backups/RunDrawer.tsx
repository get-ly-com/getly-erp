import { useEffect, useMemo, useState } from 'react';
import Drawer from '@/components/Drawer';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { kindLabel, sizeText } from '@/lib/backups/types';
import { askServer, call, many, when, type Run } from './data';
import Careful from './Careful';

type List = { tbl: string; module: string; module_label: string; rows: number; left_out: string[] | null; mode: string };
type Peek = { columns: string[]; rows: Record<string, unknown>[]; total: number };
export const listName = (tbl: string) => { const t = tbl.slice(tbl.indexOf('.') + 1).replace(/_/g, ' '); return t.charAt(0).toUpperCase() + t.slice(1); };
const cell = (v: unknown) => (v === null || v === undefined ? '' : typeof v === 'object' ? JSON.stringify(v) : String(v));
const COPY_TEXT = { stored: 'Saved', sent: 'Sent', failed: 'Failed', removed: 'Removed, older than you keep' };

// What one backup holds, and the first records of any list, read from the file itself
export default function RunDrawer({ run, onClose }: { run: Run | null; onClose: () => void }) {
  return (
    <Drawer open={!!run} title={run ? `Backup from ${when(run.taken_at || run.created_at)}` : ''} subtitle={run?.file_name} onClose={onClose} width={820}>
      {run && <Inside key={run.id} run={run} />}
    </Drawer>
  );
}

function Inside({ run }: { run: Run }) {
  const [lists, setLists] = useState<List[] | null>(null);
  const [error, setError] = useState('');
  const [find, setFind] = useState('');
  const [open, setOpen] = useState<List | null>(null);
  useEffect(() => { call<List[]>('contents', { p_run: run.id }).then(setLists).catch((e) => setError(e.message)); }, [run.id]);
  const shown = useMemo(() => (lists || []).filter((l) => `${l.module_label} ${listName(l.tbl)}`.toLowerCase().includes(find.trim().toLowerCase())), [lists, find]);

  if (open) return <PeekView run={run} list={open} onBack={() => setOpen(null)} />;
  return (
    <div className="stack">
      <p>{many(run.row_count, 'record')} in {many(run.table_count, 'list')}, and {many(run.file_count, 'uploaded file')}. {sizeText(run.bytes)}{run.encrypted ? ', protected with a password' : ''}.</p>
      {(run.warnings || []).map((w) => <Careful key={w}>{w}</Careful>)}
      <ul className="stack" style={{ gap: 4, listStyle: 'none', padding: 0, margin: 0 }}>
        {run.copies.map((c, i) => <li key={i}><strong>{c.name}</strong> <span className="muted">({kindLabel(c.kind)})</span>: {COPY_TEXT[c.status]}{c.error ? `. ${c.error}` : ''}</li>)}
      </ul>
      <ErrorNotice message={error} />
      {!lists && !error && <SkeletonTable rows={6} columns={3} />}
      {lists && lists.length > 0 && (
        <>
          <label className="stack" style={{ gap: 4 }}><span>Find a list</span><input type="search" value={find} onChange={(e) => setFind(e.target.value)} placeholder="Invoices, contacts, stock" /></label>
          <div className="table-wrap"><table>
            <thead><tr><th>Part</th><th>List</th><th className="num">Records</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>{shown.map((l) => (
              <tr key={l.tbl}>
                <td>{l.module_label}</td>
                <td className="wrap">{listName(l.tbl)}{!!l.left_out?.length && <div className="muted small">Not kept: {l.left_out.map((c) => c.replace(/_/g, ' ')).join(', ')}</div>}</td>
                <td className="num">{Number(l.rows).toLocaleString()}</td>
                <td className="num">{run.readable && <button type="button" className="small" onClick={() => setOpen(l)}>Look inside</button>}</td>
              </tr>
            ))}</tbody>
          </table></div>
          {!run.readable && <p className="muted">ErpJoy can’t reach a copy of this file any more, so its records can’t be shown here.</p>}
        </>
      )}
    </div>
  );
}

function PeekView({ run, list, onBack }: { run: Run; list: List; onBack: () => void }) {
  const [peek, setPeek] = useState<Peek | null>(null);
  const [error, setError] = useState('');
  const load = () => { setError(''); askServer<Peek>('look', 'look', run.id, { table: list.tbl }).then(setPeek).catch((e) => setError(e.message)); };
  useEffect(load, [run.id, list.tbl]);
  // Ids mean little to a reader, so they go last
  const columns = (peek?.columns || []).filter((c) => peek!.rows.some((r) => !['', '{}', '[]'].includes(cell(r[c])))).sort((a, b) => Number(/(^|_)id$/.test(a)) - Number(/(^|_)id$/.test(b)));
  return (
    <div className="stack">
      <div><button type="button" className="small" onClick={onBack}>Back to all lists</button></div>
      <h3 style={{ margin: 0 }}>{list.module_label}: {listName(list.tbl)}</h3>
      <ErrorNotice message={error} onRetry={load} />
      {!peek && !error && <div role="status"><p className="muted">Opening the backup file. A big one can take a minute.</p><SkeletonTable rows={6} columns={4} /></div>}
      {peek && (
        <>
          <p className="muted">{peek.rows.length < peek.total ? `The first ${peek.rows.length} of ${Number(peek.total).toLocaleString()} records` : many(peek.total, 'record')}, as they are in the file.</p>
          <div className="table-wrap" tabIndex={0} role="region" aria-label="Records"><table>
            <thead><tr>{columns.map((c) => <th key={c}>{c.replace(/_/g, ' ')}</th>)}</tr></thead>
            <tbody>{peek.rows.map((r, i) => <tr key={i}>{columns.map((c) => <td key={c}>{cell(r[c]).slice(0, 80)}</td>)}</tr>)}</tbody>
          </table></div>
        </>
      )}
    </div>
  );
}
