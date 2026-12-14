import { useEffect, useState } from 'react';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Move-In Day balance proof (migration 5320): the old system's trial balance beside ours on the switch date,
// account by account. The old file is saved with the import the first time, so the proof can be shown again later.

type Row = { code: string; name: string; old: number; ours: number; diff: number; match: boolean };
export type Proof = {
  ready: boolean; reason?: string; source?: string; cutover_date?: string; undone?: boolean;
  accounts?: number; differences?: number; all_match?: boolean; rows?: Row[];
};

export default function BalanceProof({ importId, initial }: { importId: string; initial?: Proof | null }) {
  const [proof, setProof] = useState<Proof | null>(initial || null);
  const [error, setError] = useState('');
  const [showAll, setShowAll] = useState(false);

  useEffect(() => {
    if (initial) return;
    rpc<Proof>('public', 'switch_import_proof', { p_import: importId, p_old: null })
      .then(setProof).catch((err: any) => setError(err.message));
  }, [importId, initial]);

  if (error) return <p className="notice" role="alert">The balance check didn’t load: {error}</p>;
  if (!proof) return <p className="muted">Checking balances…</p>;
  if (!proof.ready) return <p className="muted">{proof.reason}</p>;

  const rows = proof.rows || [];
  const shown = showAll ? rows : rows.filter((r) => !r.match).slice(0, 20);
  return (
    <section className="card stack" aria-label="Balance check">
      <strong style={{ color: proof.all_match ? 'var(--success, #067647)' : 'var(--danger, #b42318)' }}>
        {proof.all_match
          ? `Every balance matches: all ${proof.accounts} accounts agree with your old system on the switch date.`
          : `${proof.differences} of ${proof.accounts} accounts don’t match your old system on the switch date.`}
      </strong>
      {!proof.all_match && (
        <p className="muted" style={{ margin: 0 }}>
          A difference usually means transactions were already in ErpJoy before the switch date, or the old trial balance
          file was from a different date. Fix the entries or undo the import and bring it again.
        </p>
      )}
      {shown.length > 0 && (
        <div className="table-wrap"><table>
          <thead><tr><th>Account</th><th>Old system</th><th>ErpJoy</th><th>Difference</th></tr></thead>
          <tbody>{shown.map((r) => (
            <tr key={r.code}>
              <td>{r.code} {r.name}</td><td>{money(r.old)}</td><td>{money(r.ours)}</td>
              <td>{r.match ? '✓' : money(r.diff)}</td>
            </tr>))}</tbody>
        </table></div>
      )}
      {rows.length > shown.length && (
        <button type="button" className="ghost small" onClick={() => setShowAll(true)}>Show all {rows.length} accounts</button>
      )}
    </section>
  );
}
