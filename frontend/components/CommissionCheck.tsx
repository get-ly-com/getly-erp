import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Commission check (migration 6390): commission statements against what the rules give for the same period today.
// Owners, admins and accountants only; for anyone else, or before 6390 is applied, nothing is drawn.

type Bucket = 'gone' | 'refund' | 'rate' | 'missing' | 'never';
type Person = {
  user_id: string; name: string; statements: number; statement_total: number; over: number; over_already_paid: number;
  under: number; refunded_or_gone: number; never_on_statement: number; net_diff: number;
};
type Line = { name: string; bucket: Bucket; status: string | null; date: string; source: string; ref: string; item: string; paid: number; now: number };
type Check = {
  status: 'clean' | 'issues' | 'no_statements' | 'no_commission'; currency: string; from: string; sentence: string;
  totals: { over: number; under: number; never_on_statement: number; refunded_or_gone: number; over_already_paid: number; statements_not_adding_up: number; statements_checked: number };
  people: Person[]; worst_lines: Line[];
};

const BUCKET_LABEL: Record<Bucket, string> = {
  gone: 'Sale no longer counts', refund: 'Sale reduced (returns)', rate: 'Rate changed', missing: 'Sale not on statement', never: 'On no statement'
};

export default function CommissionCheck({ tenant }: { tenant: string }) {
  const [c, setC] = useState<Check | null>(null);

  useEffect(() => {
    let live = true;
    setC(null);
    rpc<Check>('analytics', 'commission_check').then((d) => live && setC(d)).catch(() => live && setC(null));
    return () => { live = false; };
  }, [tenant]);

  if (!c || c.status === 'no_commission') return null;
  const m = (v: number) => compactMoney(Number(v) || 0, c.currency);
  const bad = c.status === 'issues';
  const t = c.totals;

  return (
    <section className="card stack" id="commission-check" aria-label="Commission check">
      <span><NewTag /><span className="muted">Commission check · statements since {formatDate(c.from)}</span></span>
      <strong style={{ fontSize: 22, color: bad ? 'var(--danger, #b42318)' : 'var(--ok, #067647)' }}>
        {bad ? 'Paid commission does not match the rules' : 'Statements match the rules'}
      </strong>
      <p style={{ margin: 0 }}>{c.sentence}</p>
      {bad && (
        <p className="muted" style={{ margin: 0 }}>
          Paid too much {m(t.over)} · Paid too little {m(t.under)} · Earned but on no statement {m(t.never_on_statement)}
          {t.statements_not_adding_up > 0 ? ` · ${t.statements_not_adding_up} statement(s) not adding up` : ''}
        </p>
      )}
      {bad && !!c.people.length && (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Person</th><th className="num">Statements</th><th className="num">Paid too much</th><th className="num">Paid too little</th><th className="num">On no statement</th></tr></thead>
            <tbody>
              {c.people.filter((p) => p.over + p.under + p.never_on_statement > 0).map((p) => (
                <tr key={p.user_id}>
                  <td>{p.name}</td><td className="num">{m(p.statement_total)}</td>
                  <td className="num">{p.over > 0 ? m(p.over) : ''}{p.over_already_paid > 0 ? ` (${m(p.over_already_paid)} already paid)` : ''}</td>
                  <td className="num">{p.under > 0 ? m(p.under) : ''}</td>
                  <td className="num">{p.never_on_statement > 0 ? m(p.never_on_statement) : ''}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {bad && !!c.worst_lines.length && (
        <details>
          <summary className="muted">Largest differences</summary>
          <div className="table-wrap">
            <table>
              <thead><tr><th>Date</th><th>Person</th><th>From</th><th>Why</th><th className="num">On statement</th><th className="num">Should be</th></tr></thead>
              <tbody>
                {c.worst_lines.map((l, i) => (
                  <tr key={i}>
                    <td>{formatDate(l.date)}</td><td>{l.name}</td><td className="wrap">{l.source} {l.ref}{l.item ? `: ${l.item}` : ''}</td>
                    <td>{BUCKET_LABEL[l.bucket]}</td><td className="num">{m(l.paid)}</td><td className="num">{m(l.now)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </details>
      )}
    </section>
  );
}
