import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Tax rate mismatch (migration 6930): invoice and bill lines from the last 90 days whose tax rate differs from the item's
// own rate or from the rates in the company's country packs. Owners, admins and accountants only; for anyone else,
// before 6930 is applied, or when nothing is wrong, nothing is drawn.

type Line = {
  doc_type: 'invoice' | 'bill'; doc_id: string; number: string | null; party: string | null; date: string; line: number;
  description: string | null; net: number; charged: number; expected: number | null; basis: 'item' | 'country';
  rate_name: string; effect: number;
};
type Check = {
  base: string; country: string | null; standard: number | null; allowed: number[] | null;
  totals: { lines: number; documents: number; invoices: number; bills: number; item: number; country: number; under: number; over: number };
  lines: Line[];
};

const pct = (v: number | null) => (v == null ? '-' : `${Number(v)}%`);

export default function TaxRateCheck() {
  const [c, setC] = useState<Check | null>(null);

  useEffect(() => {
    let live = true;
    rpc<Check>('analytics', 'tax_rate_check', { p_limit: 20 }).then((d) => live && setC(d)).catch(() => live && setC(null));
    return () => { live = false; };
  }, []);

  if (!c || !c.totals.lines) return null;
  const t = c.totals;
  const m = (v: number) => compactMoney(Number(v) || 0, c.base);

  return (
    <section className="card stack" id="tax-rate-check" aria-label="Tax rate mismatch">
      <span className="muted">Tax rate mismatch, last 90 days</span>
      <strong style={{ fontSize: 22, color: 'var(--warn, #b54708)' }}>
        {t.lines} {t.lines === 1 ? 'line' : 'lines'} on {t.documents} {t.documents === 1 ? 'document' : 'documents'}
      </strong>
      <p style={{ margin: 0 }}>
        {t.item > 0 && `${t.item} charged a different rate than the item is set to. `}
        {t.country > 0 && `${t.country} used a rate that is not one of ${c.country ?? 'your country'}'s rates (${(c.allowed ?? []).map((r) => `${Number(r)}%`).join(', ')}, or 0%). `}
        {t.under > 0 && `Tax possibly under-charged: ${m(t.under)}. `}
        {t.over > 0 && `Possibly over-charged: ${m(t.over)}.`}
      </p>
      <div className="table-wrap">
        <table>
          <thead><tr><th>Document</th><th>Line</th><th>Charged</th><th>Expected</th><th>Net</th><th>Effect</th></tr></thead>
          <tbody>
            {c.lines.map((l) => (
              <tr key={`${l.doc_id}-${l.line}`}>
                <td>{l.doc_type === 'invoice' ? 'Invoice' : 'Bill'} {l.number ?? ''}{l.party ? ` · ${l.party}` : ''} <span className="muted">{l.date}</span></td>
                <td>{l.description || `Line ${l.line}`}</td>
                <td>{pct(l.charged)} <span className="muted">{l.rate_name}</span></td>
                <td>{pct(l.expected)} <span className="muted">{l.basis === 'item' ? 'item rate' : 'country rate'}</span></td>
                <td>{m(l.net)}</td>
                <td>{m(l.effect)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <p className="muted" style={{ margin: 0 }}>
        Rules: an item's own tax setting wins; other lines must use a rate from your countries' tax packs. 0% is not flagged (exports and exempt sales). Lines with no tax rate are covered by the tax checks, not here.
      </p>
    </section>
  );
}
