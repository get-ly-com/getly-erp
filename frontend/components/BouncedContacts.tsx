import { useEffect, useState } from 'react';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Bounced contacts (migration 7360): customers who owe money whose emails or messages bounce or fail, from the
// messaging hub outbox and the bounced mailing list. Owners, admins and accountants only; for anyone else, before 7360
// is applied, or when nobody is affected, nothing is drawn. Read only.

type Address = { channel: string; address: string; problem: string; error: string | null; failed_at: string | null; fail_count: number };
type Row = {
  customer_id: string; name: string; balance: number; overdue: number; oldest_days: number | null;
  reachable: boolean; action: string; addresses: Address[];
};
type View = { currency: string; count: number; unreachable: number; balance: number; overdue: number; window_days: number; customers: Row[] };

const SHOWN = 6;

export default function BouncedContacts({ tenant }: { tenant: string }) {
  const [v, setV] = useState<View | null>(null);
  const [all, setAll] = useState(false);

  useEffect(() => {
    let live = true;
    setV(null);
    rpc<View>('analytics', 'bounced_contacts').then((d) => live && setV(d)).catch(() => live && setV(null));
    return () => { live = false; };
  }, [tenant]);

  if (!v || !v.count) return null;
  const m = (x: number) => compactMoney(Number(x) || 0, v.currency);
  const rows = all ? v.customers : v.customers.slice(0, SHOWN);

  return (
    <section className="card stack" id="bounced-contacts" aria-label="Bounced contacts">
      <span className="muted">Bounced contacts</span>
      <strong style={{ fontSize: 20 }}>
        {v.count} customer{v.count === 1 ? '' : 's'} owing {m(v.balance)} cannot get your messages
      </strong>
      <p className="muted" style={{ margin: 0 }}>
        {v.unreachable} with no working email or number. {m(v.overdue)} of it is overdue. Emails and texts that bounced or failed in the last {v.window_days} days.
      </p>
      <ul className="stack" style={{ margin: 0, paddingLeft: 0, listStyle: 'none' }}>
        {rows.map((r) => (
          <li key={r.customer_id} style={{ borderTop: '1px solid var(--border, #e4e7ec)', paddingTop: 8 }}>
            <strong>{r.name}</strong>{' '}
            <span className="muted">owes {m(r.balance)}{r.overdue > 0 ? `, ${m(r.overdue)} overdue` : ''}</span>
            {!r.reachable && <span style={{ color: 'var(--danger, #b42318)' }}> · no working address</span>}
            {r.addresses.map((a) => (
              <div key={a.channel + a.address} className="muted" style={{ fontSize: 13 }}>
                {a.address} ({a.problem}{a.failed_at ? `, ${formatDate(a.failed_at)}` : ''}{a.error ? `: ${a.error}` : ''})
              </div>
            ))}
            <div style={{ fontSize: 13 }}>{r.action}</div>
          </li>
        ))}
      </ul>
      {v.customers.length > SHOWN && (
        <button type="button" onClick={() => setAll((x) => !x)}>{all ? 'Show fewer' : `Show all ${v.customers.length}`}</button>
      )}
    </section>
  );
}
