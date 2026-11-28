// Tax checks (migration 1587): rules that look across the company's own tax data on the Tax returns page.
// No rate or amount is assumed; due dates come only from a verified country pack. Hides itself if the
// function is not there yet, so the page is unchanged until the migration is applied.
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { Amount } from '@/components/AccountingKit';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';

type Status = 'ok' | 'fail' | 'review' | 'info';
type Check = { key: string; title: string; status: Status; count: number; finding: string; impact?: number; examples: any[] | null; link: string | null };
type Result = { base_currency: string; checks: Check[] };

const BADGE: Record<Status, [string, string]> = {
  fail: ['overdue', 'Fix'],
  review: ['pending', 'Review'],
  info: ['info', 'Note'],
  ok: ['approved', 'OK']
};

export default function TaxChecks({ refreshKey, onOpenReturn }: { refreshKey?: unknown; onOpenReturn: (id: string) => void }) {
  const [data, setData] = useState<Result | null>(null);
  const [hidden, setHidden] = useState(false);

  useEffect(() => {
    let live = true;
    rpc<Result>('einvoice', 'tax_checks', {})
      .then((res) => { if (live) { setData(res); setHidden(false); } })
      .catch(() => { if (live) setHidden(true); });
    return () => { live = false; };
  }, [refreshKey]);

  if (hidden || !data || !Array.isArray(data.checks)) return null;
  const issues = data.checks.filter((c) => c.status === 'fail' || c.status === 'review');
  const rest = data.checks.filter((c) => !issues.includes(c));

  const row = (c: Check) => (
    <li key={c.key} style={{ display: 'grid', gap: 4 }}>
      <div style={{ display: 'flex', gap: 8, alignItems: 'baseline', flexWrap: 'wrap' }}>
        <span className={`badge ${BADGE[c.status]?.[0] || ''}`}>{BADGE[c.status]?.[1] || c.status}</span>
        <strong>{c.title}</strong>
        {c.link && <Link href={c.link} className="small">Open</Link>}
      </div>
      <span className="small">{c.finding}</span>
      <Examples check={c} currency={data.base_currency} onOpenReturn={onOpenReturn} />
    </li>
  );

  return (
    <section className="card" aria-label="Tax checks">
      <h3 style={{ marginTop: 0 }}>
        Tax checks{' '}
        <span className="muted small">
          {issues.length ? `${issues.length} to look at` : 'Nothing to fix'}. Worked out from your own returns, invoices and bills, by rules.
        </span>
      </h3>
      {issues.length > 0 && <ul style={{ listStyle: 'none', padding: 0, margin: 0, display: 'grid', gap: 12 }}>{issues.map(row)}</ul>}
      {rest.length > 0 && (
        <details style={{ marginTop: issues.length ? 12 : 0 }}>
          <summary className="small">{issues.length ? `${rest.length} other checks` : `Show the ${rest.length} checks`}</summary>
          <ul style={{ listStyle: 'none', padding: 0, margin: '8px 0 0', display: 'grid', gap: 12 }}>{rest.map(row)}</ul>
        </details>
      )}
    </section>
  );
}

function Examples({ check, currency, onOpenReturn }: { check: Check; currency: string; onOpenReturn: (id: string) => void }) {
  const list = Array.isArray(check.examples) ? check.examples : [];
  if (!list.length || check.status === 'ok') return null;

  if (check.key === 'returns_due') {
    return (
      <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
        {list.map((p) => (
          <li key={p.from}>
            {formatDate(p.from)} to {formatDate(p.to)}
            {p.due ? <>: {p.overdue ? 'was due' : 'due'} {formatDate(p.due)}</> : null}
            {p.draft_id ? <> (draft started, <button type="button" className="link" onClick={() => onOpenReturn(p.draft_id)}>open it</button>)</> : null}
          </li>
        ))}
      </ul>
    );
  }
  if (check.key === 'changed_after_filing') {
    return (
      <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
        {list.map((p) => (
          <li key={p.id}>
            <button type="button" className="link" onClick={() => onOpenReturn(p.id)}>{formatDate(p.from)} to {formatDate(p.to)}</button>
            {' '}filed {p.filed_on ? formatDate(p.filed_on) : ''}: VAT now differs by <Amount value={Number(p.difference)} currency={currency} />
          </li>
        ))}
      </ul>
    );
  }
  return (
    <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
      {list.map((p, i) => (
        <li key={`${p.name}-${i}`}>
          {p.name}: {p.documents} {p.documents === 1 ? 'document' : 'documents'}, tax <Amount value={Number(p.tax)} currency={currency} />
        </li>
      ))}
      {check.count > list.length && <li className="muted">and {check.count - list.length} more</li>}
    </ul>
  );
}
