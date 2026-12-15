import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Contract renewal radar (migration 7070): customer and supplier contracts ending in the next 60 days that nobody has
// decided on yet, with buttons to record renew / renegotiate / end in the contract history.
// Owners, admins and accountants only; for anyone else, or before 7070 is applied, nothing is drawn.

type Item = {
  contract_id: string; number: number; title: string; side: 'customer' | 'supplier'; counterparty: string; value: number;
  currency: string | null; end_date: string; decide_by: string; days_left: number; auto_renew: boolean;
  renewal_months: number | null; state: 'notice_passed' | 'urgent' | 'soon';
};
type Radar = {
  count: number; customers: number; suppliers: number; notice_passed: number; urgent: number;
  customer_value: number; supplier_value: number; currency: string | null; items: Item[];
};
type Choice = 'renew' | 'renegotiate' | 'end';

const STATE: Record<Item['state'], string> = { notice_passed: 'Notice date passed', urgent: 'Decide within 14 days', soon: 'Decide soon' };
const CHOICES: { value: Choice; label: string }[] = [
  { value: 'renew', label: 'Renew' }, { value: 'renegotiate', label: 'Renegotiate' }, { value: 'end', label: 'Let it end' },
];

export default function ContractRenewalRadar({ tenant }: { tenant?: string }) {
  const [r, setR] = useState<Radar | null>(null);
  const [busy, setBusy] = useState('');
  const [error, setError] = useState('');

  const load = useCallback(() => {
    let live = true;
    rpc<Radar>('analytics', 'contract_renewal_radar').then((d) => live && setR(d)).catch(() => live && setR(null));
    return () => { live = false; };
  }, []);
  useEffect(() => { setR(null); return load(); }, [tenant, load]);

  const decide = async (id: string, choice: Choice) => {
    setBusy(id);
    setError('');
    try {
      await rpc('analytics', 'contract_renewal_decide', { p_contract: id, p_choice: choice });
      load();
    } catch (err) {
      setError(err instanceof Error ? err.message : 'The decision was not saved');
    } finally {
      setBusy('');
    }
  };

  if (!r) return null;
  const m = (v: number, c?: string | null) => compactMoney(Number(v) || 0, c || r.currency || undefined);

  return (
    <section className="card stack" id="renewal-radar" aria-label="Contract renewal radar">
      <span className="muted">Renewal radar, next 60 days</span>
      {r.count === 0 ? (
        <p style={{ margin: 0 }}>Every customer and supplier contract ending in the next 60 days has a renewal decision.</p>
      ) : (
        <>
          <strong style={{ fontSize: 24, color: r.notice_passed || r.urgent ? 'var(--danger, #b42318)' : undefined }}>
            {r.count} {r.count === 1 ? 'contract' : 'contracts'} with no decision
          </strong>
          <p className="muted" style={{ margin: 0 }}>
            {r.customers} customer ({m(r.customer_value)} of income) · {r.suppliers} supplier ({m(r.supplier_value)} of spend)
            {r.notice_passed ? ` · ${r.notice_passed} past the notice date` : ''}
          </p>
          {error && <p role="alert" style={{ margin: 0, color: 'var(--danger, #b42318)' }}>{error}</p>}
          <ul className="stack" style={{ listStyle: 'none', padding: 0, margin: 0 }}>
            {r.items.slice(0, 8).map((x) => (
              <li key={x.contract_id} className="stack" style={{ gap: 4, borderTop: '1px solid var(--border, #e4e7ec)', paddingTop: 8 }}>
                <span>
                  <Link href={`/dashboard/docs/contracts/${x.contract_id}`}>{x.title}</Link>
                  <span className="muted"> · {x.side === 'customer' ? 'Customer' : 'Supplier'} {x.counterparty} · {m(x.value, x.currency)}</span>
                </span>
                <span className="muted small">
                  {STATE[x.state]}: ends {x.end_date}{x.decide_by !== x.end_date ? `, notice by ${x.decide_by}` : ''}
                  {x.auto_renew ? ` · renews by itself${x.renewal_months ? ` for ${x.renewal_months} months` : ''}` : ' · lapses if nothing is done'}
                </span>
                <span style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
                  {CHOICES.map((c) => (
                    <button key={c.value} className="small ghost" disabled={busy === x.contract_id}
                      onClick={() => decide(x.contract_id, c.value)} aria-label={`${c.label}: ${x.title}`}>{c.label}</button>
                  ))}
                </span>
              </li>
            ))}
          </ul>
          {r.count > 8 && <p className="muted small" style={{ margin: 0 }}>And {r.count - 8} more.</p>}
        </>
      )}
    </section>
  );
}
