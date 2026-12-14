import { useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

export interface Drifter {
  customer_id: string;
  name: string;
  kind: 'quiet' | 'smaller';
  gap_days: number;
  days_since: number;
  last_day: string;
  year_value: number;
  why: string;
  price_rise: string | null;
  contacted_at: string | null;
  contact_note: string | null;
}

export interface DriftResult {
  currency: string;
  items: Drifter[];
  at_risk: number;
  lost: { customers: number; year_value: number };
  nudges: { contacted: number; came_back: number };
}

const KIND: Record<Drifter['kind'], string> = { quiet: 'Gone quiet', smaller: 'Ordering less' };

export function loadDrift(): Promise<DriftResult> {
  return rpc<DriftResult>('analytics', 'drift_watch');
}

// Who's drifting away (5410): customers past their usual buying rhythm or ordering less, by money at risk.
export default function DriftWatch() {
  const [res, setRes] = useState<DriftResult | null>(null);
  const [tick, setTick] = useState(0);
  const [busy, setBusy] = useState<string | null>(null);

  useEffect(() => {
    let live = true;
    loadDrift().then((r) => { if (live) setRes(r); }).catch(() => { if (live) setRes(null); });
    return () => { live = false; };
  }, [tick]);

  if (!res) return null;
  const cur = res.currency;

  const contacted = async (d: Drifter) => {
    const note = window.prompt(`What did you do for ${d.name}? (optional)`, '');
    if (note === null) return;
    setBusy(d.customer_id);
    try {
      await rpc('analytics', 'drift_contact', { p_customer: d.customer_id, p_note: note });
      toast.success(`Noted. We'll check whether ${d.name} orders again.`);
      setTick((t) => t + 1);
    } catch (err: any) {
      toast.error('It wasn’t saved', { detail: err.message });
    } finally { setBusy(null); }
  };

  return (
    <section id="drift" className="card" aria-label="Who's drifting away" style={{ marginTop: 16 }}>
      <h3 style={{ marginTop: 0 }}>Who&apos;s drifting away</h3>
      <p className="muted small" style={{ marginTop: 0 }}>
        Each customer is measured against their own buying rhythm. {res.items.length} customer(s) worth {money(res.at_risk, cur)} a year are slipping.
        {res.lost.customers > 0 ? ` ${res.lost.customers} more stopped long ago (${money(res.lost.year_value, cur)} a year when they bought).` : ''}
        {res.nudges.contacted > 0 ? ` Of ${res.nudges.contacted} you contacted this year, ${res.nudges.came_back} came back.` : ''}
      </p>
      {res.items.length === 0 ? <p className="small">Nobody is drifting. Every regular customer is buying on their usual rhythm.</p> : (
        <div style={{ overflowX: 'auto' }}>
          <table className="table small">
            <thead>
              <tr><th>Customer</th><th>What changed</th><th style={{ textAlign: 'right' }}>A year</th><th /></tr>
            </thead>
            <tbody>
              {res.items.map((d) => (
                <tr key={d.customer_id}>
                  <td><strong>{d.name}</strong><div className="muted">{KIND[d.kind]}</div></td>
                  <td>
                    {d.why}
                    {d.price_rise && <div className="muted">After a price rise: {d.price_rise}</div>}
                    {d.contacted_at && (
                      <div className="muted">Contacted {new Date(d.contacted_at).toLocaleDateString()}{d.contact_note ? ` · ${d.contact_note}` : ''}. No order since.</div>
                    )}
                  </td>
                  <td style={{ textAlign: 'right' }}>{money(d.year_value, cur)}</td>
                  <td>
                    <button type="button" className="btn ghost small" disabled={busy === d.customer_id} onClick={() => contacted(d)}>
                      I contacted them
                    </button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      <details className="small">
        <summary>How this is worked out</summary>
        <ul>
          <li>Only customers with 3 or more invoices in the last 2 years. Their usual gap is the middle gap between orders.</li>
          <li>Gone quiet: no order for more than twice their usual gap (at least 2 weeks over it).</li>
          <li>Ordering less: their last 3 orders average under 60% of what they used to order.</li>
          <li>A price rise is shown when something they buy went up in the 4 months before they slowed.</li>
          <li>After you contact someone, they count as back once a new invoice is dated after that day.</li>
        </ul>
      </details>
    </section>
  );
}
