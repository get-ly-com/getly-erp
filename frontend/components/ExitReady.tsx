import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Exit-ready company file (5530): how ready the company is for a buyer, bank or investor, what to fix first,
// and a rough value range with its reasoning. Rules only. Hides until 5530 is applied.

type Check = { key: string; title: string; status: 'pass' | 'warn' | 'fail'; finding: string; link: string };
type Val = { basis: 'ebitda' | 'revenue'; ebitda: number; revenue: number; adjust: number; multiples: number[];
  cash: number; debt: number; business_low: number; business_mid: number; business_high: number;
  equity_low: number; equity_mid: number; equity_high: number; why: string[] };
type Exit = { currency: string; as_of: string; score: number; checks: Check[]; valuation: Val };

const BADGE = { pass: ['Ready', 'paid'], warn: ['Look at', 'pending'], fail: ['Fix first', 'failed'] } as const;

export default function ExitReady() {
  const [x, setX] = useState<Exit | null>(null);
  useEffect(() => { rpc<Exit>('analytics', 'exit_ready').then(setX).catch(() => setX(null)); }, []);
  if (!x) return null;
  const v = x.valuation;
  const m = (n: number) => money(n, x.currency);
  const order = { fail: 0, warn: 1, pass: 2 };
  const checks = [...x.checks].sort((a, b) => order[a.status] - order[b.status]);

  return (
    <section className="card no-print" id="exit-ready">
      <h3 style={{ marginTop: 0 }}><NewTag />Exit-ready file <span className="muted small">· {x.score}/100 ready</span></h3>
      <p className="muted" style={{ marginTop: 0 }}>
        What a buyer, bank or investor would check first, kept up to date every day, and a rough value range with the reasoning behind it.
      </p>

      <div className="stats">
        <div className="card"><div className="muted small">Business value (rough)</div>
          <strong>{m(v.business_low)} – {m(v.business_high)}</strong><div className="muted small">middle {m(v.business_mid)}</div></div>
        <div className="card"><div className="muted small">Plus cash, minus debt</div>
          <strong>{m(v.equity_low)} – {m(v.equity_high)}</strong><div className="muted small">cash {m(v.cash)} · debt {m(v.debt)}</div></div>
      </div>
      <p className="small">
        {v.basis === 'ebitda'
          ? <>Last 12 months’ EBITDA of {m(v.ebitda)} × {v.multiples.join(' / ')}. Small private firms usually sell for 2 to 5 times EBITDA.</>
          : <>No profit yet, so this uses last 12 months’ sales of {m(v.revenue)} × {v.multiples.join(' / ')}.</>}
        {v.why.length > 0 && <> Adjusted: {v.why.join('; ')}.</>}
      </p>
      <p className="muted small">A rule-of-thumb guide to start a conversation, not a formal valuation. A buyer will look at your trade, your market and the deal itself.</p>

      <div className="table-wrap"><table>
        <thead><tr><th>Check</th><th>Status</th><th>What we found</th><th /></tr></thead>
        <tbody>{checks.map((c) => (
          <tr key={c.key}>
            <td>{c.title}</td>
            <td><span className={`badge ${BADGE[c.status][1]}`}>{BADGE[c.status][0]}</span></td>
            <td className="small">{c.finding}</td>
            <td>{c.status !== 'pass' && <Link href={c.link} className="small">Fix</Link>}</td>
          </tr>
        ))}</tbody>
      </table></div>
      <p className="muted small">The figures, statements and ratios a buyer or bank will ask for are in the lender pack below.</p>
    </section>
  );
}
