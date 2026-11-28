// Tie-out after an opening trial balance import (migration 1602): the old system's balance for each account next to
// what Getly shows on the cut-over date, and what does not agree. Rules only, no AI. Shows nothing if the check
// can't run (for example before 1602 is applied), so the import history looks the same as before.
import { useEffect, useState } from 'react';
import Modal from '@/components/Modal';
import { money } from '@/lib/api';
import { downloadCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';

type Line = {
  account_id: string; code: string; name: string; type: string;
  file_amount: number | null; getly_amount: number; difference: number;
  status: 'match' | 'difference' | 'not_in_file'; note: string | null;
};
type TieOut = {
  batch: { id: string; file_name: string; source_system: string; cutover_date: string; imported_at: string };
  summary: { accounts: number; matched: number; differences: number; not_in_file: number; total_difference: number; rows_not_imported: number; later_entries: number; tied: boolean };
  lines: Line[];
  later_entries: { entry_number: number; entry_date: string; memo: string; created_at: string }[];
};

const STATUS: Record<Line['status'], string> = { match: 'Agrees', difference: 'Differs', not_in_file: 'Not in the file' };
// Debit positive, as in the file
const amount = (n: number | null) => (n === null ? '—' : money(n));

export default function MigrationTieOut({ batchId }: { batchId: string }) {
  const [data, setData] = useState<TieOut | null>(null);
  const [open, setOpen] = useState(false);
  const [showAll, setShowAll] = useState(false);

  const load = () => rpc<TieOut>('accounting', 'migration_tieout', { p_batch: batchId }).then(setData).catch(() => setData(null));
  useEffect(() => { load(); }, [batchId]); // eslint-disable-line react-hooks/exhaustive-deps

  if (!data) return null;
  const { summary } = data;
  const toCheck = summary.differences + summary.not_in_file;
  const lines = showAll ? data.lines : data.lines.filter((l) => l.status !== 'match');

  const download = () => downloadCsv(`${data.batch.file_name.replace(/\.csv$/i, '')}-tie-out.csv`, [
    ['Code', 'Account', 'In the file', `In Getly on ${data.batch.cutover_date}`, 'Difference', 'Result', 'Note'],
    ...data.lines.map((l) => [l.code, l.name, l.file_amount ?? '', l.getly_amount, l.difference, STATUS[l.status], l.note || ''])
  ]);

  return (
    <>
      <button className="small" onClick={() => { setOpen(true); load(); }} title="Compare the file's balances with Getly on the cut-over date">
        {summary.tied ? 'Ties out' : `Tie-out: ${toCheck} to check`}
      </button>
      {open && (
        <Modal title="Tie-out" onClose={() => setOpen(false)}>
          <div className="stack">
            <p className="muted small" style={{ margin: 0 }}>
              Each account&apos;s balance in {data.batch.file_name} next to the balance Getly shows on the cut-over date, {data.batch.cutover_date}.
              Debits are positive. When everything agrees, the move is complete.
            </p>
            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(120px, 1fr))', gap: 8 }}>
              <div className="card"><div className="stat-label">Agree</div><div className="stat-value">{summary.matched}</div></div>
              <div className="card"><div className="stat-label">Differ</div><div className="stat-value">{summary.differences}</div></div>
              <div className="card"><div className="stat-label">Not in the file</div><div className="stat-value">{summary.not_in_file}</div></div>
              <div className="card"><div className="stat-label">Total off by</div><div className="stat-value">{money(summary.total_difference)}</div></div>
            </div>
            {summary.tied && <p className="small" style={{ margin: 0 }}>Every account agrees with the file.</p>}
            {summary.rows_not_imported > 0 && (
              <p className="small" style={{ margin: 0, color: 'var(--warn)' }}>{summary.rows_not_imported} rows of the file were not imported, so their accounts may not agree.</p>
            )}
            {summary.later_entries > 0 && (
              <div className="stack" style={{ gap: 4 }}>
                <strong className="small">
                  {summary.later_entries} {summary.later_entries === 1 ? 'entry was' : 'entries were'} posted after the import with a date on or before the cut-over.
                  These are the usual reason a balance moves.
                </strong>
                <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
                  {data.later_entries.map((e) => <li key={e.entry_number}>#{e.entry_number} · {e.entry_date} · {e.memo}</li>)}
                </ul>
              </div>
            )}
            <div className="table-wrap">
              <table>
                <thead><tr><th>Account</th><th className="num">In the file</th><th className="num">In Getly</th><th className="num">Difference</th><th>Result</th></tr></thead>
                <tbody>
                  {lines.map((l) => (
                    <tr key={l.account_id}>
                      <td className="wrap">{l.code} {l.name}{l.note && <div className="muted small">{l.note}</div>}</td>
                      <td className="num">{amount(l.file_amount)}</td>
                      <td className="num">{amount(l.getly_amount)}</td>
                      <td className="num">{l.status === 'match' ? '' : amount(l.difference)}</td>
                      <td>{STATUS[l.status]}</td>
                    </tr>
                  ))}
                  {!lines.length && <tr><td colSpan={5} className="empty">Nothing to check</td></tr>}
                </tbody>
              </table>
            </div>
            <div className="row" style={{ gap: 8 }}>
              <button className="small" onClick={() => setShowAll(!showAll)}>{showAll ? 'Show only what to check' : `Show all ${summary.accounts} accounts`}</button>
              <button className="small" onClick={download}>Download as CSV</button>
            </div>
          </div>
        </Modal>
      )}
    </>
  );
}
