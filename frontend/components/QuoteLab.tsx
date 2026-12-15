import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney, plural } from '@/lib/format';
import Segmented from '@/components/ui/Segmented';

// Quote win/loss lab (migration 5750): which answered quotes were won, by price, speed to send, margin, who sent them
// and customer type, plus why quotes were lost. Owners, admins and accountants only; for anyone else, or before 5750
// is applied, nothing is drawn.

type Band = { label: string; won: number; lost: number; answered: number; win_rate: number; won_value: number };
type Lab = {
  status: 'ok' | 'not_enough'; currency: string; days: number; min_answered?: number;
  answered: number; won: number; lost: number; declined?: number; expired?: number; win_rate?: number;
  won_value?: number; lost_value?: number; median_days_to_win?: number | null; open_quotes: number; open_value: number;
  recent_win_rate?: number | null; previous_win_rate?: number | null; target_margin_pct?: number;
  by_price?: Band[]; by_send_speed?: Band[]; by_margin?: Band[]; by_staff?: Band[]; by_customer?: Band[];
  send_time_known?: number; margin_known?: number;
  lost_reasons?: { reason: string; quotes: number; value: number }[]; lost_with_reason?: number; lost_without_reason?: number;
  insights: string[];
};
type View = 'by_price' | 'by_send_speed' | 'by_margin' | 'by_staff' | 'by_customer';

const VIEWS: { value: View; label: string }[] = [
  { value: 'by_price', label: 'Price' }, { value: 'by_send_speed', label: 'Speed to send' }, { value: 'by_margin', label: 'Margin' },
  { value: 'by_staff', label: 'Who sent it' }, { value: 'by_customer', label: 'Customer' }
];

export default function QuoteLab({ tenant }: { tenant: string }) {
  const [lab, setLab] = useState<Lab | null>(null);
  const [view, setView] = useState<View>('by_price');

  useEffect(() => {
    let live = true;
    setLab(null);
    rpc<Lab>('analytics', 'quote_lab').then((d) => live && setLab(d)).catch(() => live && setLab(null));
    return () => { live = false; };
  }, [tenant]);

  if (!lab) return null;
  if (lab.status === 'not_enough') {
    if (lab.answered === 0 && lab.open_quotes === 0) return null;
    return (
      <section className="card stack" id="quote-lab" aria-label="Quote win and loss lab">
        <span><NewTag /><span className="muted">Quote win/loss lab</span></span>
        <p className="muted" style={{ margin: 0 }}>
          Needs {lab.min_answered} answered quotes in the last {lab.days} days to find patterns. You have {lab.answered} so far.
        </p>
      </section>
    );
  }

  const m = (v: number | null | undefined) => compactMoney(Number(v) || 0, lab.currency);
  const bands = (lab[view] as Band[] | undefined) ?? [];
  const drop = lab.recent_win_rate != null && lab.previous_win_rate != null ? lab.recent_win_rate - lab.previous_win_rate : null;
  const hint = view === 'by_send_speed' && lab.send_time_known != null && lab.send_time_known < lab.answered
    ? `Send time is known for ${lab.send_time_known} of ${lab.answered} quotes.`
    : view === 'by_margin' && lab.margin_known != null
      ? `Margin needs stock items with a cost on the quote lines: known for ${lab.margin_known} of ${lab.answered} quotes. Bands follow your ${lab.target_margin_pct}% target.`
      : '';

  return (
    <section className="card stack" id="quote-lab" aria-label="Quote win and loss lab">
      <div className="row" style={{ justifyContent: 'space-between', alignItems: 'baseline' }}>
        <span className="muted">Quote win/loss lab · last {lab.days} days</span>
        <span className="muted">{plural(lab.answered, 'answered quote')}</span>
      </div>
      <div className="row" style={{ alignItems: 'baseline', gap: 16, flexWrap: 'wrap' }}>
        <strong style={{ fontSize: 28 }}>{Math.round(lab.win_rate ?? 0)}% won</strong>
        <span className="muted">{lab.won} won ({m(lab.won_value)}) · {lab.lost} lost ({m(lab.lost_value)})
          {lab.expired ? ` · ${lab.expired} of them expired with no answer` : ''}</span>
      </div>
      {drop !== null && (
        <p className="muted" style={{ margin: 0, color: drop <= -10 ? 'var(--danger, #b42318)' : undefined }}>
          Last 90 days: {Math.round(lab.recent_win_rate ?? 0)}% won, against {Math.round(lab.previous_win_rate ?? 0)}% in the 90 days before.
        </p>
      )}
      {!!lab.insights.length && (
        <ul style={{ margin: 0, paddingLeft: 18 }}>{lab.insights.map((s) => <li key={s}>{s}</li>)}</ul>
      )}

      <Segmented label="Break the win rate down by" value={view} onChange={setView} options={VIEWS} size="sm" />
      {bands.length === 0 ? (
        <p className="muted" style={{ margin: 0 }}>Not enough data for this view yet.{hint ? ` ${hint}` : ''}</p>
      ) : (
        <div className="stack" style={{ gap: 6 }}>
          {bands.map((b) => (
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
          {hint && <p className="muted" style={{ margin: 0 }}>{hint}</p>}
          {bands.some((b) => b.answered < 5) && <p className="muted" style={{ margin: 0 }}>Grey bars have fewer than 5 answered quotes, so treat them as a hint.</p>}
        </div>
      )}

      <div>
        <strong>Why quotes were lost</strong>
        {lab.lost_reasons && lab.lost_reasons.length > 0 ? (
          <p className="muted" style={{ margin: 0 }}>
            {lab.lost_reasons.map((r) => `${r.reason} (${r.quotes})`).join(', ')}
            {lab.lost_without_reason ? ` · ${lab.lost_without_reason} lost with no reason recorded` : ''}
          </p>
        ) : (
          <p className="muted" style={{ margin: 0 }}>
            No reasons recorded. A quote takes its reason from the deal it belongs to: mark the deal lost and pick why.
          </p>
        )}
      </div>
      <p className="muted" style={{ margin: 0 }}>
        Still open: {plural(lab.open_quotes, 'quote')} worth {m(lab.open_value)}, not counted above until they are answered or expire.
        {lab.median_days_to_win != null ? ` Won quotes are usually accepted within ${Math.max(1, Math.round(lab.median_days_to_win))} days.` : ''}
      </p>
    </section>
  );
}
