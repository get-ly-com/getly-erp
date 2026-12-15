import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// Manual journal watch (migration 6630): manual journals that are large, round, back-dated, weekend or touch cash/revenue,
// and who entered them. Owners, admins and accountants only; for anyone else, or before 6630 is applied, nothing is drawn.

type Entry = {
  entry_id: string; number: number; entry_date: string; posted_on: string; user: string; total: number;
  memo: string; reasons: string[]; risk: 'high' | 'medium' | 'low';
};
type Person = { user: string; manual: number; flagged: number; high: number; flagged_amount: number };
type Watch = {
  currency: string; days: number; manual_count: number; flagged_count: number; high_count: number; flagged_amount: number;
  sentence: string; by_user: Person[]; entries: Entry[];
};

const day = (iso: string) => new Date(`${iso}T00:00:00`).toLocaleDateString(undefined, { day: 'numeric', month: 'short' });

export default function ManualJournalWatch() {
  const [w, setW] = useState<Watch | null>(null);

  useEffect(() => {
    let live = true;
    rpc<Watch>('analytics', 'manual_journal_watch').then((d) => live && setW(d)).catch(() => live && setW(null));
    return () => { live = false; };
  }, []);

  if (!w || !w.manual_count) return null;
  const m = (v: number) => compactMoney(Number(v) || 0, w.currency);
  const people = w.by_user.filter((p) => p.flagged > 0);

  return (
    <section className="card stack" id="manual-journals" aria-label="Manual journal watch">
      <h2 style={{ margin: 0 }}><NewTag />Manual journal watch</h2>
      <p style={{ margin: 0 }}>{w.sentence}</p>
      {w.flagged_count > 0 && (
        <p className="muted" style={{ margin: 0 }}>
          {m(w.flagged_amount)} in flagged journals. Listed when a journal is large, back-dated, or has two or more of: round amount, weekend, cash or revenue.
        </p>
      )}
      {!!w.entries.length && (
        <table aria-label="Flagged manual journals">
          <thead><tr><th>Journal</th><th>Posted</th><th>By</th><th style={{ textAlign: 'right' }}>Amount</th><th>Why</th></tr></thead>
          <tbody>
            {w.entries.map((e) => (
              <tr key={e.entry_id}>
                <td>#{e.number}{e.memo ? ` ${e.memo}` : ''}</td>
                <td>{day(e.posted_on)}</td>
                <td>{e.user}</td>
                <td style={{ textAlign: 'right' }}>{m(e.total)}</td>
                <td style={{ color: e.risk === 'high' ? 'var(--danger, #b42318)' : undefined }}>{e.reasons.join('; ')}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
      {!!people.length && (
        <p className="muted" style={{ margin: 0 }}>
          By person: {people.map((p) => `${p.user} ${p.flagged} of ${p.manual}`).join(', ')}
        </p>
      )}
    </section>
  );
}
