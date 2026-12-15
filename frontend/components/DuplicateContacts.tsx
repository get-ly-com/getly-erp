import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Duplicate customers and suppliers (migration 6250): likely duplicate records side by side, with what is owed and how many
// documents each one has. Read only: nothing is merged here. Rules only, no AI.
// Owners, admins and accountants only; hides until 6250 is applied, when the person may not see it, or when nothing is found.

type Side = {
  id: string; name: string; email: string | null; phone: string | null; tax_number: string | null; active: boolean;
  created_at: string; documents: number; last_document: string | null; open_balance: number;
};
type Reason = 'tax_number' | 'email' | 'phone' | 'name' | 'similar_name';
type Pair = {
  a: Side; b: Side; reasons: Reason[]; score: number; confidence: 'high' | 'medium'; name_similarity: number | null;
  different_tax_numbers: boolean; split: boolean; combined_open: number;
};
type Kind = { pairs: number; likely: number; split: number; combined_open: number; rows: Pair[] };
type Report = { currency: string; as_of: string; customers: Kind; suppliers: Kind; pairs: number; likely: number; search: string };

const REASON_LABEL: Record<Reason, string> = {
  tax_number: 'Same tax number', email: 'Same email', phone: 'Same phone', name: 'Same name', similar_name: 'Similar name'
};
const SHOWN = 8;

function SideCell({ s, docWord, cur }: { s: Side; docWord: string; cur: (v: number) => string }) {
  return (
    <td>
      <b>{s.name}</b>{!s.active && <span className="badge pending" style={{ marginLeft: 6 }}>Inactive</span>}
      <div className="muted small">
        {[s.tax_number, s.email, s.phone].filter(Boolean).join(' · ') || 'No tax number, email or phone'}
      </div>
      <div className="small">
        {s.documents} {docWord}{s.documents === 1 ? '' : 's'}
        {s.last_document ? `, last ${formatDate(s.last_document)}` : ''} ·{' '}
        <b className={s.open_balance > 0 ? 'text-danger' : ''}>{cur(s.open_balance)}</b> {docWord === 'invoice' ? 'owed to you' : 'you owe'}
      </div>
    </td>
  );
}

function PairTable({ title, kind, docWord, cur, page }: { title: string; kind: Kind; docWord: string; cur: (v: number) => string; page: string }) {
  const [all, setAll] = useState(false);
  if (kind.pairs === 0) return null;
  const rows = all ? kind.rows : kind.rows.slice(0, SHOWN);
  return (
    <div style={{ marginBottom: 12 }}>
      <h3 style={{ marginBottom: 4 }}><NewTag />{title} <span className="muted small">{kind.pairs} possible pair{kind.pairs === 1 ? '' : 's'}</span></h3>
      <div className="table-wrap"><table>
        <thead><tr><th>One record</th><th>Other record</th><th>Why they look the same</th></tr></thead>
        <tbody>{rows.map((p) => (
          <tr key={`${p.a.id}-${p.b.id}`}>
            <SideCell s={p.a} docWord={docWord} cur={cur} />
            <SideCell s={p.b} docWord={docWord} cur={cur} />
            <td>
              <span className={`badge ${p.confidence === 'high' ? 'failed' : 'pending'}`}>{p.confidence === 'high' ? 'Likely' : 'Possible'}</span>
              {p.reasons.map((r) => <div key={r} className="small">{REASON_LABEL[r]}</div>)}
              {p.different_tax_numbers && <div className="small text-danger">Tax numbers differ</div>}
              {p.split && <div className="small">Balance split: {cur(p.combined_open)} across both</div>}
            </td>
          </tr>
        ))}</tbody>
      </table></div>
      {kind.rows.length > SHOWN && (
        <p className="small"><button type="button" className="btn" onClick={() => setAll(!all)}>{all ? `Show the top ${SHOWN}` : `Show all ${kind.rows.length}`}</button>{' '}
          <a href={page}>Open the {title.toLowerCase()} list</a></p>
      )}
    </div>
  );
}

export default function DuplicateContacts() {
  const [r, setR] = useState<Report | null>(null);
  useEffect(() => { rpc<Report>('analytics', 'dup_contacts').then(setR).catch(() => setR(null)); }, []);
  if (!r || r.pairs === 0) return null;
  const cur = (v: number) => money(v, r.currency);

  return (
    <section className="card" id="duplicate-contacts" aria-labelledby="duplicate-contacts-title">
      <h2 id="duplicate-contacts-title" style={{ marginTop: 0 }}>Customers and suppliers that may be the same</h2>
      <p className="muted" style={{ marginTop: 0 }}>
        Records that share a tax number, email or phone, or have the same or a very similar name. Each side shows what is owed and how
        many documents it holds, so you can see where one customer or supplier&apos;s balance is split. Nothing is merged for you:
        open each record and decide.
      </p>
      <p className="small">
        <b>{r.likely}</b> likely · <b>{r.pairs}</b> possible pairs
        {r.customers.split + r.suppliers.split > 0 && <> · <b>{r.customers.split + r.suppliers.split}</b> with documents on both records</>}
      </p>
      <PairTable title="Customers" kind={r.customers} docWord="invoice" cur={cur} page="/dashboard/accounting/customers" />
      <PairTable title="Suppliers" kind={r.suppliers} docWord="bill" cur={cur} page="/dashboard/accounting/vendors" />
      <p className="muted small">
        Likely = score 80 or more. Records with different tax numbers are treated as different companies unless the email or phone also
        matches. Shared mailboxes such as info@ count only with another match. Search: {r.search}. Checked {formatDate(r.as_of)}.
      </p>
    </section>
  );
}
