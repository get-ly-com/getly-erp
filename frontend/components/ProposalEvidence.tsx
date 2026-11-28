import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// The records behind a finance Brain proposal, re-read now (planning.proposal_evidence, migration 1647).
// Each line says which record, its amount and status today, why the rule picked it, and flags anything
// paid, edited or deleted since the proposal. Hides itself if the function isn't there or can't be read.

type Item = {
  key: string; record_type: string; record_id: string | null; number: string | null; name: string | null; date: string | null;
  amount: number | null; currency: string | null; status: string | null; link: string | null; rule: string | null;
  state: 'current' | 'changed' | 'missing' | 'not_a_record'; changes: string[];
};
type Evidence = { supported: boolean; can_see_money?: boolean; hidden?: number; changed?: number; items?: Item[] };

const TYPE: Record<string, string> = {
  invoice: 'Invoice', bill: 'Bill', purchase_order: 'Purchase order', sales_order: 'Sales order', bank_line: 'Bank line',
  expense_claim: 'Expense claim', customer: 'Customer', item: 'Item', employee: 'Employee', note: 'Forecast'
};

export default function ProposalEvidence({ proposalId }: { proposalId: string }) {
  const [data, setData] = useState<Evidence | null>(null);
  useEffect(() => {
    let live = true;
    rpc<Evidence>('planning', 'proposal_evidence', { p_proposal: proposalId })
      .then((d) => { if (live) setData(d); })
      .catch(() => { if (live) setData(null); });
    return () => { live = false; };
  }, [proposalId]);

  if (!data?.supported || !data.items || (data.items.length === 0 && !data.hidden)) return null;
  const changed = Number(data.changed || 0);

  return (
    <details className="small" open={changed > 0}>
      <summary>
        <strong>Evidence</strong> · {data.items.length} {data.items.length === 1 ? 'record' : 'records'}
        {changed > 0 && <> · <span className="badge rejected">{changed} changed since proposal</span></>}
      </summary>
      <ul style={{ margin: '6px 0 0', paddingLeft: 18 }}>
        {data.items.map((i) => (
          <li key={i.key} style={{ marginBottom: 4 }}>
            <span className="muted">{TYPE[i.record_type] || i.record_type}</span>{' '}
            {i.link && i.state !== 'missing' ? <Link href={i.link}>{i.number || i.name || 'Open'}</Link> : <span>{i.number || i.name || ''}</span>}
            {i.number && i.name ? <span> · {i.name}</span> : null}
            {i.date ? <span className="muted"> · {new Date(`${String(i.date).slice(0, 10)}T00:00:00`).toLocaleDateString()}</span> : null}
            {i.amount != null ? <span className="num"> · {money(Number(i.amount), i.currency || undefined, 2)}</span> : null}
            {i.status ? <span className="muted"> · {i.status}</span> : null}
            {(i.state === 'changed' || i.state === 'missing') && <span className="badge rejected" style={{ marginLeft: 6 }}>Changed since proposal</span>}
            {i.rule && <div className="muted">{i.rule}</div>}
            {(i.state === 'changed' || i.state === 'missing') && i.changes.length > 0 && <div className="muted">{i.changes.join('; ')}</div>}
          </li>
        ))}
      </ul>
      {!data.can_see_money && <p className="muted" style={{ margin: '4px 0 0' }}>Amounts are hidden for your role{data.hidden ? `, and ${data.hidden} payroll or bank ${data.hidden === 1 ? 'record is' : 'records are'} not shown` : ''}.</p>}
    </details>
  );
}
