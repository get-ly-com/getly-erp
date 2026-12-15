import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';

// Owner's weekly letter (5650): every Monday a plain-English letter worked out by rules from the daily numbers,
// the overdue invoices, the cash forecast and the decision diary: three numbers that matter, what changed since
// last week, and up to three things to do. The latest letter is shown open; earlier weeks are one click away.
// Same people as the CEO view (owner, admin, accountant). Hides until 5650 is applied.

type Num = { key: string; label: string; text: string; vs: string; tone: 'good' | 'bad' | 'flat' };
type Change = { key: string; text: string; tone: 'good' | 'bad' };
type Todo = { text: string; link: string };
type Letter = {
  id: string; week_start: string; as_of: string; headline: string; subject: string; body: string; created_at: string;
  sections: { stale: boolean; numbers: Num[]; changes: Change[]; todo: Todo[] };
};
type View = { week_start: string; letters: Letter[] };

const TONE: Record<string, string | undefined> = { good: 'var(--good)', bad: 'var(--bad)' };

function LetterBody({ l }: { l: Letter }) {
  const s = l.sections;
  return (
    <div className="stack" style={{ gap: 10 }}>
      {s.stale && <p className="small" style={{ margin: 0, color: 'var(--warn)' }}>
        These numbers are from {formatDate(l.as_of)}, so they may be out of date.
      </p>}
      <div style={{ display: 'flex', gap: 12, flexWrap: 'wrap' }}>
        {s.numbers.map((n) => (
          <div key={n.key} className="card" style={{ flex: '1 1 180px', margin: 0 }}>
            <div className="small muted">{n.label}</div>
            <div style={{ fontSize: 22, fontWeight: 600, color: TONE[n.tone] }}>{n.text}</div>
            <div className="small muted">{n.vs}</div>
          </div>
        ))}
      </div>
      <div>
        <b>What changed since last week</b>
        {s.changes.length === 0
          ? <p className="muted small" style={{ margin: '4px 0 0' }}>Nothing moved by much, or there is no snapshot from a week earlier to compare with.</p>
          : <ul style={{ margin: '4px 0 0' }}>{s.changes.map((c) => <li key={c.key} style={{ color: TONE[c.tone] }}>{c.text}</li>)}</ul>}
      </div>
      <div>
        <b>What to do this week</b>
        <ol style={{ margin: '4px 0 0' }}>
          {s.todo.map((t, i) => <li key={i}>{t.text} <Link href={t.link}>Open</Link></li>)}
        </ol>
      </div>
    </div>
  );
}

export default function WeeklyLetter() {
  const [v, setV] = useState<View | null>(null);
  const [pick, setPick] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  const load = useCallback(() => { rpc<View>('analytics', 'letter_view').then(setV).catch(() => setV(null)); }, []);
  useEffect(load, [load]);
  if (!v) return null;

  const write = async () => {
    setBusy(true);
    try { setV(await rpc<View>('analytics', 'letter_generate')); setPick(null); toast.success('Letter written'); }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
    finally { setBusy(false); }
  };

  const shown = v.letters.find((l) => l.id === pick) ?? v.letters[0];
  const thisWeek = v.letters[0]?.week_start === v.week_start;

  return (
    <div id="letter">
      <Card title={<><NewTag />Your weekly letter</>} aside={<span className="muted small">
        {shown ? `Week of ${formatDate(shown.week_start)}` : 'Arrives every Monday'}
      </span>}>
        {!shown ? (
          <p className="muted" style={{ marginTop: 0 }}>
            No letter yet. One is written every Monday from your daily numbers, overdue invoices and cash forecast.
          </p>
        ) : (
          <>
            <p style={{ margin: '0 0 8px' }}><b>{shown.headline}</b></p>
            <LetterBody l={shown} />
          </>
        )}
        <p style={{ display: 'flex', gap: 8, flexWrap: 'wrap', marginBottom: 0 }}>
          <button type="button" className="button small" disabled={busy} onClick={write}>
            {thisWeek ? 'Rewrite this week’s letter with today’s numbers' : 'Write this week’s letter now'}
          </button>
        </p>
        {v.letters.length > 1 && (
          <div style={{ marginTop: 10 }}>
            <span className="small muted">Earlier letters: </span>
            {v.letters.map((l) => (
              <button key={l.id} type="button" className={`ghost small${l.id === shown?.id ? ' active' : ''}`} onClick={() => setPick(l.id)}>
                {formatDate(l.week_start)} · {l.headline}
              </button>
            ))}
          </div>
        )}
      </Card>
    </div>
  );
}
