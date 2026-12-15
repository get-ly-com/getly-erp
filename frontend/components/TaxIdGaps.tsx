import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Customer tax ID gaps (6730): business customers invoiced in the last 12 months whose tax number is missing, a placeholder,
// or does not fit the format used in their country, with the invoice value affected. Rules only, no AI.
// Owners, admins and accountants only; hides until 6730 is applied, when the person may not see it, or when nothing is wrong.

type Issue = 'missing' | 'placeholder' | 'bad_format';
type Basis = 'buyer_record' | 'number_prefix' | 'company_home' | null;
type Row = {
  id: string; name: string; tax_number: string | null; issue: Issue; country: string | null; basis: Basis;
  rule: string | null; example: string | null; invoices: number; value: number; tax: number; last_on: string;
};
type Gaps = {
  base: string; as_of: string; from: string;
  totals: {
    business_customers: number; not_checked: number; consumers_skipped: number; consumers_value: number; flagged: number;
    invoices: number; value: number; tax: number; missing: number; placeholder: number; bad_format: number; assumed_country: number;
  };
  customers: Row[];
};

const ISSUE_LABEL: Record<Issue, string> = { missing: 'No tax number', placeholder: 'Not a real number', bad_format: 'Wrong format' };
const BASIS_LABEL: Record<Exclude<Basis, null>, string> = {
  buyer_record: 'country from the e-invoicing record', number_prefix: 'country from the number prefix', company_home: 'assumed your home country'
};
const SHOWN = 10;

export default function TaxIdGaps() {
  const [g, setG] = useState<Gaps | null>(null);
  const [all, setAll] = useState(false);
  useEffect(() => { rpc<Gaps>('analytics', 'customer_tax_id_gaps').then(setG).catch(() => setG(null)); }, []);
  if (!g || g.totals.flagged === 0) return null;

  const t = g.totals;
  const cur = (v: number) => money(v, g.base);
  const rows = all ? g.customers : g.customers.slice(0, SHOWN);

  return (
    <section className="card" id="tax-id-gaps" aria-labelledby="tax-id-gaps-title">
      <h2 id="tax-id-gaps-title" style={{ marginTop: 0 }}><NewTag />Customers with a tax number gap</h2>
      <p className="muted" style={{ marginTop: 0 }}>
        Business customers invoiced since {formatDate(g.from)} whose tax number is missing, is not a real number, or does not fit the
        format used in their country. Many tax offices and e-invoicing systems reject invoices with a bad buyer number.
      </p>
      <p className="small">
        <b className="text-danger">{t.flagged}</b> of {t.business_customers} business customers ·{' '}
        <b>{cur(t.value)}</b> invoiced to them ({t.invoices} invoice{t.invoices === 1 ? '' : 's'}, <b>{cur(t.tax)}</b> tax) ·{' '}
        {t.missing} missing, {t.placeholder} not a real number, {t.bad_format} wrong format
      </p>

      <div className="table-wrap"><table>
        <thead><tr><th>Customer</th><th>Problem</th><th>Saved number</th><th>Expected</th><th className="num">Invoices</th><th className="num">Invoiced</th></tr></thead>
        <tbody>{rows.map((r) => (
          <tr key={r.id}>
            <td><b>{r.name}</b><div className="muted small">last invoice {formatDate(r.last_on)}</div></td>
            <td><span className={`badge ${r.issue === 'missing' ? 'failed' : 'pending'}`}>{ISSUE_LABEL[r.issue]}</span></td>
            <td>{r.tax_number ? <code>{r.tax_number}</code> : <span className="muted">-</span>}</td>
            <td className="small">
              {r.rule ? <>{r.country}: {r.rule}<div className="muted">e.g. {r.example}{r.basis ? ` (${BASIS_LABEL[r.basis]})` : ''}</div></>
                : <span className="muted">{r.country ? `${r.country}: no format rule, so only blanks are checked` : 'No country known'}</span>}
            </td>
            <td className="num">{r.invoices}</td>
            <td className="num"><b>{cur(r.value)}</b></td>
          </tr>
        ))}</tbody>
      </table></div>
      {g.customers.length > SHOWN && (
        <p className="small"><button type="button" className="btn" onClick={() => setAll(!all)}>{all ? 'Show the top 10' : `Show all ${g.customers.length}`}</button></p>
      )}
      <p className="muted small">
        Business customer = has any tax number saved, is linked to a CRM company, or has a company word in the name; {t.consumers_skipped} other
        customer{t.consumers_skipped === 1 ? '' : 's'} ({cur(t.consumers_value)} invoiced) were treated as consumers and left out. Formats are shape
        checks only (length, digits, fixed letters); they cannot tell whether the number is registered. {t.not_checked > 0 && `${t.not_checked} business customers are in countries with no format rule yet, so only blanks are checked for them. `}
        {t.assumed_country > 0 && `${t.assumed_country} wrong-format rows assume the customer is in your home country; if one is abroad, set its country in its e-invoicing details.`}
      </p>
    </section>
  );
}
