import { useCallback, useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { api, formatDate, today } from '@/lib/api';
import { compactMoney, plural } from '@/lib/format';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';

// Quote expiry follow-up (migration 7420): open quotes that run out within the next few days and that nobody has
// followed up since they were sent, soonest first, with one tap to create the follow-up task. Owners, admins and
// accountants only; for anyone else, or before 7420 is applied, nothing is drawn.

type Row = {
  quote_id: string; quote_number: string; customer: string; total: number; sent_on: string; days_since_sent: number;
  valid_until: string; expires_in_days: number; deal_id: string | null; contact_id: string | null;
  company_id: string | null; planned: boolean; planned_due: string | null; sent_by: string | null;
};
type Expiry = {
  days: number; currency: string; expiring: number; expiring_value: number;
  no_follow_up: number; no_follow_up_value: number; no_follow_up_planned: number; list: Row[];
  lapsed_90: number; lapsed_90_value: number; lapsed_90_no_follow_up: number;
};

const WINDOWS = [3, 7, 14];

export default function QuoteExpiry({ tenant }: { tenant: string }) {
  const [data, setData] = useState<Expiry | null>(null);
  const [days, setDays] = useState('7');
  const [busy, setBusy] = useState<string | null>(null);

  const load = useCallback((d: number) => rpc<Expiry>('analytics', 'qx7420_expiring', { p_days: d }), []);

  useEffect(() => {
    let live = true;
    setData(null);
    load(Number(days)).then((d) => live && setData(d)).catch(() => live && setData(null));
    return () => { live = false; };
  }, [tenant, days, load]);

  const createTask = async (row: Row) => {
    setBusy(row.quote_id);
    try {
      // The usual CRM task endpoint, so the task also shows in Activities
      await api.post('/api/crm/activities', {
        kind: 'task', subject: `Follow up on quote ${row.quote_number} before it expires (${row.customer})`, due_on: today(),
        deal_id: row.deal_id || undefined, contact_id: row.contact_id || undefined, company_id: row.company_id || undefined
      });
      toast.success('Task created', { detail: `Follow up on ${row.quote_number}, due today, in Activities` });
      setData(await load(Number(days)));
    } catch (e: any) {
      toast.error('Could not create the task', { detail: e?.message || 'Try again' });
    } finally {
      setBusy(null);
    }
  };

  if (!data || data.expiring + data.lapsed_90 === 0) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, data.currency);
  const cold = data.no_follow_up > 0;
  const when = (n: number) => (n <= 0 ? 'expires today' : n === 1 ? 'expires tomorrow' : `expires in ${n} days`);

  return (
    <section className="card stack" id="quote-expiry" aria-label="Quotes about to expire with no follow-up">
      <div className="row" style={{ justifyContent: 'space-between', alignItems: 'baseline', flexWrap: 'wrap', gap: 8 }}>
        <span className="muted">Quotes about to expire</span>
        <Segmented label="Expiring within" value={days} onChange={setDays} size="sm"
          options={WINDOWS.map((d) => ({ value: String(d), label: `${d} days` }))} />
      </div>
      <div className="row" style={{ alignItems: 'baseline', gap: 16, flexWrap: 'wrap' }}>
        <strong style={{ fontSize: 28, color: cold ? 'var(--danger, #b42318)' : undefined }}>{data.no_follow_up}</strong>
        <span className="muted">
          {cold
            ? `of ${plural(data.expiring, 'open quote')} expiring within ${data.days} days had no follow-up since they were sent, worth ${m(data.no_follow_up_value)}`
            : data.expiring > 0
              ? `All ${plural(data.expiring, 'quote')} expiring within ${data.days} days (${m(data.expiring_value)}) have had a follow-up.`
              : `No open quote expires within ${data.days} days.`}
        </span>
      </div>

      {data.list.length > 0 && (
        <div className="stack" style={{ gap: 6 }}>
          {data.list.map((r) => (
            <div key={r.quote_id} className="row" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
              <span>
                <strong>{r.quote_number}</strong> · {r.customer} · {m(r.total)}
                <span className="muted"> · {when(r.expires_in_days)} ({formatDate(r.valid_until)}) · sent {plural(r.days_since_sent, 'day')} ago</span>
              </span>
              {r.planned
                ? <span className="muted">Task planned{r.planned_due ? ` for ${formatDate(r.planned_due)}` : ''}</span>
                : <button type="button" disabled={busy === r.quote_id} onClick={() => createTask(r)}>
                    {busy === r.quote_id ? 'Creating...' : 'Create follow-up task'}
                  </button>}
            </div>
          ))}
          {data.no_follow_up > data.list.length && <p className="muted" style={{ margin: 0 }}>Showing the first {data.list.length}, soonest expiry first.</p>}
        </div>
      )}

      <p className="muted" style={{ margin: 0 }}>
        {data.lapsed_90 > 0
          ? `Last 90 days: ${plural(data.lapsed_90, 'quote')} (${m(data.lapsed_90_value)}) ran out with no answer, ${data.lapsed_90_no_follow_up} of them with no follow-up at all. `
          : ''}
        A follow-up is a call, email, meeting or task finished after the quote was sent, on its deal or contact.
      </p>
    </section>
  );
}
