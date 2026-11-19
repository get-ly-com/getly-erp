import Head from 'next/head';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import { formatDate, money } from '@/lib/api';
import { getSupabase } from '@/lib/supabase';
import p from '@/styles/public.module.css';

// Public: an author or artist opens this from the private link the publisher sent. No sign-in.
export default function AuthorPortal() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [info, setInfo] = useState<any>(null);
  const [missing, setMissing] = useState('');
  useEffect(() => {
    if (!router.isReady) return;
    if (!/^[0-9a-f]{64}$/.test(token)) { setMissing('This link is not available'); return; }
    getSupabase().schema('marketing').rpc('media_author_portal', { p_token: token }).then(({ data, error }) => {
      if (error) setMissing(error.code === 'P0001' ? error.message : 'Something went wrong. Please try again.');
      else setInfo(data);
    });
  }, [router.isReady, token]);
  const cur = info?.base_currency;
  const right = { textAlign: 'right' as const };
  return (
    <div className={p.page}>
      <Head><title>{info ? `Royalties | ${info.company}` : 'Royalties'}</title><meta name="robots" content="noindex" /></Head>
      <div className={p.wrap}>
        {missing && <div className={p.panel}><h2>{missing}</h2><p>The link may have been replaced. Please ask the company that sent it.</p></div>}
        {!missing && !info && <div className={p.panel} role="status">Loading…</div>}
        {info && (
          <div className={p.panel}>
            <p className="muted">{info.company}</p>
            <h1>{info.title}</h1>
            <p>
              Royalties for <strong>{info.payee}</strong>.{' '}
              {info.tiers ? `Rates: ${info.tiers.map((t: any) => `${t.rate_pct}% from ${t.from_units} copies`).join(', ')}.` : `Rate: ${info.rate_pct}%${Number(info.per_unit) ? ` plus ${money(info.per_unit, cur)} a copy` : ''}.`}
              {Number(info.reserve_pct) ? ` ${info.reserve_pct}% is held back against returns for a while, then paid.` : ''}
            </p>
            {Number(info.advance) > 0 && <p>Advance {money(info.advance, cur)}, earned back so far {money(info.recouped, cur)}.</p>}
            <p>Sales since your last statement: {info.unbilled.units} copies, {money(info.unbilled.net_revenue, cur)} net.</p>
            <h2>Statements</h2>
            {info.statements.length === 0 ? <p className="muted">No statements yet.</p> : (
              <div className="table-wrap"><table>
                <thead><tr><th>Period</th><th style={right}>Copies</th><th style={right}>Earned</th><th style={right}>Held</th><th style={right}>Released</th><th style={right}>Against advance</th><th style={right}>Due to you</th><th>Paid</th></tr></thead>
                <tbody>{info.statements.map((s: any, i: number) => (
                  <tr key={i}>
                    <td>{formatDate(s.period_start)} to {formatDate(s.period_end)}</td>
                    <td style={right}>{s.units}</td>
                    <td style={right}>{money(s.earned, cur)}</td>
                    <td style={right}>{money(s.reserve_held, cur)}</td>
                    <td style={right}>{money(s.reserve_released, cur)}</td>
                    <td style={right}>{money(s.recouped, cur)}</td>
                    <td style={right}><strong>{money(s.payable, cur)}</strong>{s.currency && s.currency !== cur && <div className="muted small">{money(s.payable_fx, s.currency)}</div>}</td>
                    <td>{s.paid_at ? formatDate(s.paid_at) : 'Not yet'}</td>
                  </tr>
                ))}</tbody>
              </table></div>
            )}
            <h2>Sales by month</h2>
            {info.by_month.length === 0 ? <p className="muted">No sales in the last two years.</p> : (
              <div className="table-wrap"><table>
                <thead><tr><th>Month</th><th style={right}>Copies</th><th style={right}>Net sales</th></tr></thead>
                <tbody>{info.by_month.map((m: any) => <tr key={m.month}><td>{m.month}</td><td style={right}>{m.units}</td><td style={right}>{money(m.net_revenue, cur)}</td></tr>)}</tbody>
              </table></div>
            )}
          </div>
        )}
      </div>
    </div>
  );
}
