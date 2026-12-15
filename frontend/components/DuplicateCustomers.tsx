import { useEffect, useState } from 'react';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Duplicate customers (6860): customer records that look like the same customer entered twice (same tax number,
// email or phone, or the same or a very similar name), with the history and credit each one holds. Report only:
// nothing is merged. Owners, admins and accountants only; hides until 6860 is applied or when the person may not see it.

type Reason = 'tax' | 'email' | 'phone' | 'name' | 'similar_name';
type Side = {
  id: string; name: string; email: string | null; phone: string | null; tax_number: string | null; is_active: boolean;
  credit_limit: number | null; created_on: string; invoices: number; last_on: string | null; sales: number; owed: number;
};
type Pair = {
  a: Side; b: Side; reasons: Reason[]; strong: boolean; name_score: number | null; combined_owed: number;
  lowest_limit: number | null; history_split: boolean; credit_hidden: boolean;
};
type Result = {
  base: string; as_of: string; pairs: Pair[];
  totals: { pairs: number; strong: number; customers: number; history_split: number; credit_hidden: number };
};

const REASON_LABEL: Record<Reason, string> = {
  tax: 'Same tax number', email: 'Same email', phone: 'Same phone', name: 'Same name', similar_name: 'Similar name'
};
const SHOWN = 10;

export default function DuplicateCustomers() {
  const [r, setR] = useState<Result | null>(null);
  const [all, setAll] = useState(false);
  const [busy, setBusy] = useState<string | null>(null);
  const [err, setErr] = useState<string | null>(null);
  const load = () => rpc<Result>('analytics', 'dc6860_duplicate_customers').then(setR).catch(() => setR(null));
  useEffect(() => { load(); }, []);
  if (!r || r.totals.pairs === 0) return null;

  const cur = (v: number) => money(v, r.base);
  const rows = all ? r.pairs : r.pairs.slice(0, SHOWN);
  const notSame = async (p: Pair) => {
    const key = `${p.a.id}:${p.b.id}`;
    setBusy(key); setErr(null);
    try {
      await rpc('analytics', 'dc6860_not_same_mark', { p_a: p.a.id, p_b: p.b.id });
      await load();
    } catch (e) {
      setErr(e instanceof Error ? e.message : 'Could not save that');
    } finally {
      setBusy(null);
    }
  };
  const side = (s: Side) => (
    <div>
      <b>{s.name}</b>{!s.is_active && <span className="muted small"> (inactive)</span>}
      <div className="muted small">{[s.tax_number, s.email, s.phone].filter(Boolean).join(' · ') || 'No tax number, email or phone'}</div>
      <div className="small">
        {s.invoices} invoice{s.invoices === 1 ? '' : 's'}{s.last_on ? `, last ${formatDate(s.last_on)}` : ''} · sold {cur(s.sales)} · owes {cur(s.owed)}
        {s.credit_limit !== null && <> · limit {cur(s.credit_limit)}</>}
      </div>
    </div>
  );

  return (
    <section className="card" id="duplicate-customers" aria-labelledby="duplicate-customers-title">
      <h2 id="duplicate-customers-title" style={{ marginTop: 0 }}>Possible duplicate customers</h2>
      <p className="muted" style={{ marginTop: 0 }}>
        Customers that look like the same customer entered twice. Their sales history and credit are split across the records,
        so each one looks smaller than the real customer. This is a list to check: nothing is merged or changed.
      </p>
      <p className="small">
        <b>{r.totals.pairs}</b> possible pair{r.totals.pairs === 1 ? '' : 's'} · <b>{r.totals.strong}</b> share a tax number, email or phone ·{' '}
        <b>{r.totals.history_split}</b> with invoices on both records ·{' '}
        <b className={r.totals.credit_hidden > 0 ? 'text-danger' : ''}>{r.totals.credit_hidden}</b> over a credit limit only when added together
      </p>
      {err && <p className="small text-danger" role="alert">{err}</p>}
      <div className="table-wrap"><table>
        <thead><tr><th>Why</th><th>Record 1</th><th>Record 2</th><th className="num">Owed together</th><th /></tr></thead>
        <tbody>{rows.map((p) => {
          const key = `${p.a.id}:${p.b.id}`;
          return (
            <tr key={key}>
              <td>
                {p.reasons.map((x) => (
                  <div key={x} className="small">{REASON_LABEL[x]}{x === 'similar_name' && p.name_score !== null ? ` (${Math.round(p.name_score * 100)}%)` : ''}</div>
                ))}
                {p.strong && <span className="badge pending">Likely</span>}
              </td>
              <td>{side(p.a)}</td>
              <td>{side(p.b)}</td>
              <td className="num">
                {cur(p.combined_owed)}
                {p.credit_hidden && p.lowest_limit !== null && (
                  <div className="small text-danger">Over the {cur(p.lowest_limit)} limit</div>
                )}
              </td>
              <td>
                <button type="button" className="btn" disabled={busy === key} onClick={() => notSame(p)}
                  title="Hide this pair. Neither customer is changed.">Not the same</button>
              </td>
            </tr>
          );
        })}</tbody>
      </table></div>
      {r.pairs.length > SHOWN && (
        <p className="small"><button type="button" className="btn" onClick={() => setAll(!all)}>{all ? 'Show the first 10' : `Show all ${r.pairs.length}`}</button></p>
      )}
      <p className="muted small">
        Matched inside your company only. Phones compare the last 9 digits, names ignore punctuation and words such as LLC, Ltd or
        Trading, and similar names must start the same and be at least 80% alike. Values shared by more than 10 customers are ignored.
        To combine two records, move the invoices yourself and mark the old one inactive.
      </p>
    </section>
  );
}
