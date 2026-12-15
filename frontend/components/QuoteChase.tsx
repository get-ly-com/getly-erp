import NewTag from '@/components/NewTag';
import { useCallback, useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { api, formatDate, today } from '@/lib/api';
import { compactMoney, plural } from '@/lib/format';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';

// Quote follow-up timer (migration 6220): sent quotes nobody has followed up within N days, the win rate by how fast the
// first follow-up came, and today's chase list with one tap to create the task. Owners, admins and accountants only;
// for anyone else, or before 6220 is applied, nothing is drawn.

type ChaseRow = {
  quote_id: string; quote_number: string; customer: string; total: number; sent_on: string; days_since_sent: number;
  valid_until: string | null; expires_in_days: number | null; deal_id: string | null; contact_id: string | null;
  company_id: string | null; planned: boolean; planned_due: string | null; sent_by: string | null;
};
type Band = { label: string; won: number; lost: number; answered: number; win_rate: number };
type Chase = {
  status: 'ok' | 'not_enough'; currency: string; n_days: number; days: number; min_answered: number;
  open_quotes: number; open_value: number; unchased: number; unchased_value: number; unchased_planned: number;
  chase: ChaseRow[]; answered: number; won: number; lost: number; skipped_fast: number;
  median_days_to_first_follow_up: number | null; by_follow_up: Band[]; insights: string[];
};

const DAYS = [2, 3, 5, 7];

export default function QuoteChase({ tenant }: { tenant: string }) {
  const [data, setData] = useState<Chase | null>(null);
  const [n, setN] = useState('3');
  const [busy, setBusy] = useState<string | null>(null);

  const load = useCallback((days: number) => rpc<Chase>('analytics', 'quote_chase', { p_n: days }), []);

  useEffect(() => {
    let live = true;
    setData(null);
    load(Number(n)).then((d) => live && setData(d)).catch(() => live && setData(null));
    return () => { live = false; };
  }, [tenant, n, load]);

  const createTask = async (row: ChaseRow) => {
    setBusy(row.quote_id);
    try {
      // The usual CRM task endpoint, so the task also shows in Activities
      await api.post('/api/crm/activities', {
        kind: 'task', subject: `Follow up on quote ${row.quote_number} (${row.customer})`, due_on: today(),
        deal_id: row.deal_id || undefined, contact_id: row.contact_id || undefined, company_id: row.company_id || undefined
      });
      toast.success('Task created', { detail: `Follow up on ${row.quote_number}, due today, in Activities` });
      setData(await load(Number(n)));
    } catch (e: any) {
      toast.error('Could not create the task', { detail: e?.message || 'Try again' });
    } finally {
      setBusy(null);
    }
  };

  if (!data || data.open_quotes + data.answered === 0) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, data.currency);
  const late = data.unchased > 0;

  return (
    <section className="card stack" id="quote-chase" aria-label="Quote follow-up timer">
      <div className="row" style={{ justifyContent: 'space-between', alignItems: 'baseline', flexWrap: 'wrap', gap: 8 }}>
        <span><NewTag /><span className="muted">Quote follow-up timer</span></span>
        <Segmented label="Days without a follow-up" value={n} onChange={setN} size="sm"
          options={DAYS.map((d) => ({ value: String(d), label: `${d} days` }))} />
      </div>
      <div className="row" style={{ alignItems: 'baseline', gap: 16, flexWrap: 'wrap' }}>
        <strong style={{ fontSize: 28, color: late ? 'var(--danger, #b42318)' : undefined }}>{data.unchased}</strong>
        <span className="muted">
          {late
            ? `of ${plural(data.open_quotes, 'open quote')} sent ${data.n_days}+ days ago with no follow-up, worth ${m(data.unchased_value)}`
            : `No open quote has gone ${data.n_days} days without a follow-up (${plural(data.open_quotes, 'open quote')}, ${m(data.open_value)}).`}
        </span>
      </div>

      {data.chase.length > 0 && (
        <div className="stack" style={{ gap: 6 }}>
          <strong>Chase today</strong>
          {data.chase.map((r) => (
            <div key={r.quote_id} className="row" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
              <span>
                <strong>{r.quote_number}</strong> · {r.customer} · {m(r.total)}
                <span className="muted"> · sent {formatDate(r.sent_on)} ({r.days_since_sent} days ago)
                  {r.expires_in_days != null ? ` · ${r.expires_in_days <= 0 ? 'expires today' : `expires in ${plural(r.expires_in_days, 'day')}`}` : ''}</span>
              </span>
              {r.planned
                ? <span className="muted">Task planned{r.planned_due ? ` for ${formatDate(r.planned_due)}` : ''}</span>
                : <button type="button" disabled={busy === r.quote_id} onClick={() => createTask(r)}>
                    {busy === r.quote_id ? 'Creating...' : 'Create follow-up task'}
                  </button>}
            </div>
          ))}
          {data.unchased > data.chase.length && <p className="muted" style={{ margin: 0 }}>Showing the first {data.chase.length}: quotes expiring soon, then the largest.</p>}
        </div>
      )}

      <div>
        <strong>Win rate by days to the first follow-up</strong>
        {data.status === 'not_enough' ? (
          <p className="muted" style={{ margin: 0 }}>
            Needs {data.min_answered} answered quotes in the last {data.days} days. You have {data.answered} so far.
          </p>
        ) : (
          <div className="stack" style={{ gap: 6 }}>
            {data.insights.length > 0 && <ul style={{ margin: 0, paddingLeft: 18 }}>{data.insights.map((s) => <li key={s}>{s}</li>)}</ul>}
            {data.by_follow_up.map((b) => (
              <div key={b.label}>
                <div className="row" style={{ justifyContent: 'space-between' }}>
                  <span>{b.label}</span>
                  <span className="muted">{Math.round(b.win_rate)}% won · {b.won} of {b.answered}</span>
                </div>
                <div role="progressbar" aria-valuemin={0} aria-valuemax={100} aria-valuenow={Math.round(b.win_rate)} aria-label={`${b.label} win rate`}
                  style={{ height: 8, borderRadius: 4, background: 'var(--border, #e4e7ec)', overflow: 'hidden' }}>
                  <div style={{ width: `${Math.min(100, b.win_rate)}%`, height: '100%', background: b.answered < 5 ? 'var(--muted, #98a2b3)' : 'var(--ok, #067647)' }} />
                </div>
              </div>
            ))}
            <p className="muted" style={{ margin: 0 }}>
              A follow-up is a call, email, meeting or task finished after the quote was sent, on its deal or contact.
              {data.median_days_to_first_follow_up != null ? ` The usual first follow-up comes ${data.median_days_to_first_follow_up} days after sending.` : ''}
              {data.skipped_fast ? ` ${plural(data.skipped_fast, 'quote')} answered within a day left out.` : ''}
              {data.by_follow_up.some((b) => b.answered < 5) ? ' Grey bars have fewer than 5 answered quotes.' : ''}
            </p>
          </div>
        )}
      </div>
    </section>
  );
}
