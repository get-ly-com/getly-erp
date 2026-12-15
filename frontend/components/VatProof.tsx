import Link from 'next/link';
import { useEffect, useState } from 'react';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';

// VAT proof for the lender pack (migration 5340): month by month, the VAT the books say is owed, whether the VAT boxes
// agree with the VAT accounts in the ledger, and whether a filed return covers that month. Prints with the pack.

type Row = { month: string; sales_vat: number; purchase_vat: number; net_vat: number; ledger_difference: number; ledger_matches: boolean; active: boolean; filed: boolean; filed_on: string | null; filed_reference: string | null };
type Proof = { months: number; currency: string; active_months: number; filed_months: number; unfiled_months: number; mismatch_months: number; net_vat_total: number; rows: Row[] };

const monthName = (iso: string) => new Date(`${iso}T00:00:00`).toLocaleDateString(undefined, { month: 'short', year: 'numeric' });

export default function VatProof({ months = 12 }: { months?: number }) {
  const [p, setP] = useState<Proof | null>(null);
  const [error, setError] = useState('');
  useEffect(() => {
    rpc<Proof>('accounting', 'vat_proof', { p_months: months }).then(setP).catch((err: any) => setError(err.message));
  }, [months]);

  if (error) return <div className="card"><p className="muted" style={{ margin: 0 }}>The VAT proof didn’t load: {error}</p></div>;
  if (!p) return <div className="card"><p className="muted" style={{ margin: 0 }}>Checking VAT…</p></div>;
  if (p.active_months === 0) return null;

  const allGood = p.mismatch_months === 0 && p.unfiled_months === 0;
  return (
    <section className="card stack" aria-label="VAT proof">
      <h2 style={{ margin: 0 }}>VAT proof, last {p.months} months</h2>
      <p style={{ margin: 0 }}>
        <strong style={{ color: allGood ? 'var(--success, #067647)' : 'var(--danger, #b42318)' }}>
          {p.mismatch_months === 0 ? 'The VAT figures agree with the ledger in every month.' : `${p.mismatch_months} month${p.mismatch_months === 1 ? '' : 's'} where the VAT figures don’t agree with the ledger.`}
          {' '}{p.filed_months} of {p.active_months} months with VAT are covered by a filed return.
        </strong>
      </p>
      {p.unfiled_months > 0 && (
        <p className="muted no-print" style={{ margin: 0 }}>
          A lender will ask about months with no filed return. File them in <Link href="/dashboard/accounting/tax-returns">Tax returns</Link>, or mark ones you filed outside ErpJoy as filed.
        </p>
      )}
      <div className="table-wrap"><table>
        <thead><tr><th>Month</th><th>VAT on sales</th><th>VAT on purchases</th><th>Net VAT</th><th>Ledger</th><th>Return</th></tr></thead>
        <tbody>{p.rows.filter((r) => r.active).map((r) => (
          <tr key={r.month}>
            <td>{monthName(r.month)}</td>
            <td>{money(r.sales_vat)}</td>
            <td>{money(r.purchase_vat)}</td>
            <td>{money(r.net_vat)}</td>
            <td>{r.ledger_matches ? '✓ Agrees' : <span className="badge failed">Off by {money(r.ledger_difference)}</span>}</td>
            <td>{r.filed ? `Filed${r.filed_reference ? ` (${r.filed_reference})` : ''}` : <span className="badge pending">Not filed</span>}</td>
          </tr>))}</tbody>
      </table></div>
      <p className="muted small" style={{ margin: 0 }}>Total net VAT over the period: {money(p.net_vat_total)} {p.currency}.</p>
    </section>
  );
}
