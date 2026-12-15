import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Quote win rate (migration 6870): win rate by salesperson, customer and size band, and the stage where quotes die.
// Owners, admins and accountants only; for anyone else, or before 6870 is applied, nothing is drawn.

type Band = { label: string; answered: number; won: number; lost: number; stuck: number; win_rate: number; won_value: number };
type Stage = { stage: string; label: string; quotes: number; value: number };
type WinRate = {
  status: 'ok' | 'not_enough'; currency: string; answered: number; won: number; min_answered?: number;
  win_rate?: number; conversion_rate?: number; stages: Stage[];
  by_salesperson?: Band[]; by_customer?: Band[]; by_size?: Band[];
  stuck_quotes: { quote_id: string; quote_number: string; total: number }[]; insights: string[];
};

const LEAKS = ['never_sent', 'gone_quiet', 'expired', 'declined', 'won_stuck'];

function Bands({ title, rows }: { title: string; rows?: Band[] }) {
  if (!rows?.length) return null;
  return (
    <div className="table-wrap">
      <table>
        <caption className="muted" style={{ textAlign: 'left' }}>{title}</caption>
        <thead><tr><th>{title.replace('By ', '')}</th><th className="num">Answered</th><th className="num">Won</th><th className="num">Win rate</th></tr></thead>
        <tbody>
          {rows.map((b) => (
            <tr key={b.label}><td className="wrap">{b.label}</td><td className="num">{b.answered}</td><td className="num">{b.won}</td><td className="num">{Math.round(b.win_rate)}%</td></tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

export default function QuoteWinRate({ tenant }: { tenant: string }) {
  const [w, setW] = useState<WinRate | null>(null);

  useEffect(() => {
    let live = true;
    setW(null);
    rpc<WinRate>('analytics', 'wr6870_win_rate').then((d) => live && setW(d)).catch(() => live && setW(null));
    return () => { live = false; };
  }, [tenant]);

  if (!w || !w.stages?.some((s) => s.quotes > 0)) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, w.currency);
  const leaks = w.stages.filter((s) => LEAKS.includes(s.stage) && s.quotes > 0);

  return (
    <section className="card stack" id="win-rate" aria-label="Quote win rate">
      <span className="muted">Quote win rate (last 12 months)</span>
      {w.status === 'ok' ? (
        <>
          <strong style={{ fontSize: 28 }}>{Math.round(w.win_rate ?? 0)}%</strong>
          <span className="muted" style={{ margin: 0 }}>
            {w.won} of {w.answered} answered quotes won · {Math.round(w.conversion_rate ?? 0)}% became an order or invoice
          </span>
        </>
      ) : (
        <p style={{ margin: 0 }}>{w.answered} answered quotes so far. The win rate shows from {w.min_answered ?? 10}.</p>
      )}
      {!!leaks.length && (
        <p style={{ margin: 0 }}>
          <strong>Where quotes die:</strong> {leaks.map((s) => `${s.label} ${s.quotes} (${m(s.value)})`).join(' · ')}
        </p>
      )}
      {w.insights.map((s) => <p key={s} style={{ margin: 0 }}>{s}</p>)}
      {!!w.stuck_quotes.length && (
        <p className="muted" style={{ margin: 0 }}>
          Accepted with no order or invoice: {w.stuck_quotes.map((q) => (
            <a key={q.quote_id} href={`/dashboard/crm/quote/${q.quote_id}`} style={{ marginRight: 8 }}>{q.quote_number} ({m(q.total)})</a>
          ))}
        </p>
      )}
      {w.status === 'ok' && (
        <>
          <Bands title="By salesperson" rows={w.by_salesperson} />
          <Bands title="By customer" rows={w.by_customer} />
          <Bands title="By quote size" rows={w.by_size} />
        </>
      )}
    </section>
  );
}
