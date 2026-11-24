import Head from 'next/head';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import { formatDate, money } from '@/lib/api';
import { getSupabase } from '@/lib/supabase';
import p from '@/styles/public.module.css';

// Public: a subscriber's own usage page, opened from the private link their provider sent. No sign-in.
export default function LineUsage() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [info, setInfo] = useState<any>(null);
  const [missing, setMissing] = useState('');
  useEffect(() => {
    if (!router.isReady) return;
    if (!/^[0-9a-f]{64}$/.test(token)) { setMissing('This link is not available'); return; }
    getSupabase().schema('marketing').rpc('isp_usage_portal', { p_token: token }).then(({ data, error }) => {
      if (error) setMissing(error.code === 'P0001' ? error.message : 'Something went wrong. Please try again.');
      else setInfo(data);
    });
  }, [router.isReady, token]);
  const cur = info?.currency;
  const cap = info?.plan?.data_cap_gb ? Number(info.plan.data_cap_gb) : null;
  const used = Number(info?.this_month?.gb_used || 0);
  const right = { textAlign: 'right' as const };
  const status = info?.status === 'active' ? 'Connected' : info?.status === 'suspended' ? 'Suspended: please pay any overdue bill to reconnect' : info?.status;
  return (
    <div className={p.page}>
      <Head><title>{info ? `My usage | ${info.company}` : 'My usage'}</title><meta name="robots" content="noindex" /></Head>
      <div className={p.wrap}>
        {missing && <div className={p.panel}><h2>{missing}</h2><p>The link may have been replaced. Please ask your provider for a new one.</p></div>}
        {!missing && !info && <div className={p.panel} role="status">Loading…</div>}
        {info && (
          <div className={p.panel}>
            <p className="muted">{info.company}</p>
            <h1>{info.customer}</h1>
            <p>{info.address}{info.account_no ? ` · Account ${info.account_no}` : ''} · {status}</p>
            {info.outages.length > 0 && <div className="card"><strong>Known problem in your area:</strong> {info.outages.map((o: any) => o.summary).join('; ')}. We are working on it.</div>}
            {info.plan && (
              <p>Plan: <strong>{info.plan.name}</strong>{info.plan.down_mbps ? `, ${info.plan.down_mbps} Mbps down` : ''}{cap ? `, ${cap} GB a month` : ', unlimited data'}
                {cap && Number(info.plan.overage_per_gb) ? ` (extra data ${money(info.plan.overage_per_gb, cur)} a GB)` : ''}.</p>
            )}
            <h2>This month</h2>
            <p>Data used: <strong>{used} GB</strong>{cap ? ` of ${cap} GB (${Math.min(100, Math.round((used / cap) * 100))}%)` : ''}.</p>
            {cap && (
              <div style={{ background: 'var(--border)', borderRadius: 6, height: 10 }} aria-hidden="true">
                <div style={{ width: `${Math.min(100, (used / cap) * 100)}%`, background: used > cap ? 'var(--danger)' : 'var(--accent)', height: 10, borderRadius: 6 }} />
              </div>
            )}
            {(Number(info.this_month.call_minutes) > 0 || Number(info.this_month.texts) > 0) && (
              <p>Calls: {info.this_month.call_minutes} minutes · Texts: {info.this_month.texts} · Charges so far: {money(info.this_month.call_and_text_charges, cur)}</p>
            )}
            {info.numbers.length > 0 && <p>Your numbers: {info.numbers.join(', ')}</p>}
            <h2>Past months</h2>
            {info.usage.length === 0 ? <p className="muted">No usage recorded yet.</p> : (
              <div className="table-wrap"><table>
                <thead><tr><th>Month</th><th style={right}>Data used</th><th style={right}>Extra data billed</th></tr></thead>
                <tbody>{info.usage.map((u: any) => <tr key={u.period}><td>{String(u.period).slice(0, 7)}</td><td style={right}>{u.gb_used} GB</td><td style={right}>{u.overage_amount ? money(u.overage_amount, cur) : '–'}</td></tr>)}</tbody>
              </table></div>
            )}
            <h2>Bills</h2>
            {info.bills.length === 0 ? <p className="muted">No bills yet.</p> : (
              <div className="table-wrap"><table>
                <thead><tr><th>Bill</th><th>Date</th><th>Due</th><th style={right}>Amount</th><th style={right}>Left to pay</th></tr></thead>
                <tbody>{info.bills.map((b: any) => (
                  <tr key={b.number}><td>{b.number}</td><td>{formatDate(b.date)}</td><td>{formatDate(b.due_date)}</td><td style={right}>{money(b.amount, cur)}</td>
                    <td style={right}>{Number(b.left_to_pay) > 0 ? money(b.left_to_pay, cur) : 'Paid'}</td></tr>
                ))}</tbody>
              </table></div>
            )}
          </div>
        )}
      </div>
    </div>
  );
}
