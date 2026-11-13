import Head from 'next/head';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import SchoolCard, { Card } from '@/components/SchoolCard';
import { formatDate, money } from '@/lib/api';
import { getSupabase } from '@/lib/supabase';
import styles from '@/styles/core.module.css';

// Public page a parent opens from the private link the school sends. No account needed:
// the link itself is the key, and it shows only this parent's own children.

type Child = {
  name: string; classes: string[] | null;
  attendance: { days: number; present: number; absent: number; late: number; recent_absences: string[] };
  report_cards: Card[];
  fees: { account: string; balance: number; currency: string | null; plans: number; open_invoices: { number: string; due_date: string | null; due: number }[] } | null;
};
type Portal = { school: string; parent: string; children: Child[] };

export default function ParentPortal() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [data, setData] = useState<Portal | null>(null);
  const [error, setError] = useState('');

  useEffect(() => {
    if (!token) return;
    (async () => {
      const { data: result, error: err } = await getSupabase().schema('learning').rpc('portal_guardian', { p_token: token });
      if (err) setError(err.message || 'That didn’t work. Please try again.');
      else setData(result as Portal);
    })();
  }, [token]);

  return (
    <main className={styles.portal}>
      <Head><title>{data ? `${data.school}: your children` : 'Parent page'}</title><meta name="robots" content="noindex" /></Head>
      {!data && !error && <p className="muted">Loading…</p>}
      {!data && error && <div className="card"><h1>This link doesn’t work</h1><p className="muted">{error}. Ask the school to send you a new link.</p></div>}
      {data && (
        <div className="stack">
          <header>
            <p className="muted small">{data.school}</p>
            <h1>Hello, {data.parent}</h1>
            <p className="muted">Attendance for the last 90 days, report cards and fees for your children. Please keep this link private.</p>
          </header>
          {data.children.length === 0 && <div className="card"><p className="muted">No children are linked to you yet. Please ask the school.</p></div>}
          {data.children.map((child) => {
            const att = child.attendance;
            return (
              <section key={child.name} className="card stack">
                <div>
                  <h2>{child.name}</h2>
                  <p className="muted">{(child.classes || []).join(', ')}</p>
                </div>

                <div className="stats">
                  <div className="card"><span className="muted small">Attendance, last 90 days</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{att.days ? `${Math.round((100 * att.present) / att.days)}%` : 'Not marked yet'}</strong><span className="muted small">{att.present} of {att.days} days{att.late ? `, ${att.late} late` : ''}</span></div>
                  <div className="card"><span className="muted small">Days absent</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{att.absent}</strong><span className="muted small">{att.recent_absences.slice(0, 3).map(formatDate).join(', ')}</span></div>
                  <div className="card"><span className="muted small">Fees due</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{child.fees ? money(child.fees.balance, child.fees.currency || undefined) : '—'}</strong><span className="muted small">{child.fees ? `Billed to ${child.fees.account}` : 'Ask the school about fees'}</span></div>
                </div>

                {child.fees && child.fees.open_invoices.length > 0 && (
                  <div className="table-wrap">
                    <table>
                      <thead><tr><th>Invoice</th><th>Due</th><th>Amount due</th></tr></thead>
                      <tbody>{child.fees.open_invoices.map((i) => <tr key={i.number}><td>{i.number}</td><td>{i.due_date ? formatDate(i.due_date) : '—'}</td><td>{money(i.due, child.fees!.currency || undefined)}</td></tr>)}</tbody>
                    </table>
                  </div>
                )}

                <h3>Report cards</h3>
                {child.report_cards.length === 0 ? <p className="muted">No report cards yet.</p> : child.report_cards.map((card) => (
                  <div key={card.term?.id} className="stack">
                    <h4>{card.term?.name}{card.percent !== null ? ` · ${Number(card.percent)}% · grade ${card.grade}` : ''}</h4>
                    <SchoolCard card={card} />
                  </div>
                ))}
              </section>
            );
          })}
        </div>
      )}
    </main>
  );
}
