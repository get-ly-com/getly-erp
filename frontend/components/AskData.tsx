import { FormEvent, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import TileBody from '@/components/DashboardTile';
import { toast } from '@/components/Toast';
import { shape, TileKind } from '@/lib/dashboardTiles';
import { rpc } from '@/lib/db';
import s from '@/styles/dashboards.module.css';

// Ask a question about invoices, deals, leads, bookings, stock or chats in plain words.
// The database reads it with fixed rules (analytics.ask_data, no AI), says how it read it,
// and answers with the same report engine the tiles use. An answer can be pinned as a tile.

type Chip = { kind: string; text: string; assumed?: boolean };
type Answer =
  | { understood: true; spec: Record<string, any>; read_as: Chip[]; title: string; result: any }
  | { understood: false; message: string; examples: string[] };

const EXAMPLES = [
  'Unpaid invoices by customer this year',
  'Profit by month this year',
  'What did we spend on bad debts',
  'Top customers last quarter',
  'How many deals did we win this year',
  'Bookings per month by service',
  'Which items are running low'
];
const MAX = 300;

const kindFor = (spec: Record<string, any>): TileKind =>
  spec.by_month ? 'line' : !spec.group || spec.group === 'none' ? 'kpi' : 'bar';

export default function AskData({ dashboardId, canPin, onPinned }: { dashboardId?: string; canPin?: boolean; onPinned?: () => void }) {
  const [text, setText] = useState('');
  const [asked, setAsked] = useState('');
  const [answer, setAnswer] = useState<Answer | null>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [pinning, setPinning] = useState(false);

  const ask = async (question: string) => {
    const q = question.trim();
    if (!q || busy) return;
    setBusy(true);
    setError('');
    setText(q);
    try {
      setAnswer(await rpc<Answer>('analytics', 'ask_data', { p_text: q }));
      setAsked(q);
    } catch (err: any) {
      setAnswer(null);
      setError(err.message || 'That question didn’t work. Please try again.');
    } finally {
      setBusy(false);
    }
  };

  const submit = (e: FormEvent) => {
    e.preventDefault();
    ask(text);
  };

  const pin = async () => {
    if (!answer || !answer.understood || !dashboardId) return;
    setPinning(true);
    const base = answer.title.slice(0, 80);
    try {
      let report: { id: string };
      try {
        report = await rpc('analytics', 'save_report', { p_report: null, p_name: base, p_spec: answer.spec });
      } catch (err: any) {
        if (!/already a report called/i.test(err.message || '')) throw err;
        const stamp = ` (${new Date().toLocaleString('en-GB', { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' })})`;
        report = await rpc('analytics', 'save_report', { p_report: null, p_name: base.slice(0, 80 - stamp.length) + stamp, p_spec: answer.spec });
      }
      await rpc('analytics', 'save_tile', {
        p_dashboard: dashboardId,
        p_id: null,
        p_data: { title: base, kind: kindFor(answer.spec), size: 'medium', source: 'report', report_id: report.id }
      });
      toast.success('Pinned to this dashboard', { detail: 'It was also saved under Reports.' });
      onPinned?.();
    } catch (err: any) {
      toast.error('It wasn’t pinned', { detail: err.message });
    } finally {
      setPinning(false);
    }
  };

  const data = answer && answer.understood ? shape({ type: 'report', data: answer.result }) : null;

  return (
    <section className={s.ask} aria-label="Ask about your data">
      <form className={s.askForm} onSubmit={submit} role="search">
        <label htmlFor="ask-data" className="sr-only">Ask a question about your data</label>
        <input
          id="ask-data"
          type="search"
          value={text}
          maxLength={MAX}
          placeholder="Ask about your data, for example “profit by month this year”"
          onChange={(e) => setText(e.target.value)}
          autoComplete="off"
        />
        <button className="primary" type="submit" disabled={busy || !text.trim()}>{busy ? 'Looking…' : 'Ask'}</button>
      </form>

      {!answer && !error && (
        <div className={s.askExamples}>
          <span className="muted small">Try:</span>
          {EXAMPLES.map((q) => <button key={q} type="button" className="small ghost" onClick={() => ask(q)}>{q}</button>)}
        </div>
      )}

      <ErrorNotice message={error} onRetry={() => ask(text)} />

      {answer && answer.understood === false && (
        <div className={s.askAnswer} role="status">
          <p>{answer.message}</p>
          <div className={s.askExamples}>
            <span className="muted small">Try:</span>
            {(answer.examples?.length ? answer.examples : EXAMPLES).map((q) => <button key={q} type="button" className="small ghost" onClick={() => ask(q)}>{q}</button>)}
          </div>
        </div>
      )}

      {answer && answer.understood && (
        <div className={s.askAnswer} role="status" aria-live="polite">
          <div className={s.askHead}>
            <div>
              <p className="muted small">I read “{asked}” as</p>
              <div className={s.askChips}>
                {answer.read_as.map((c, i) => (
                  <span key={i} className={s.chip} title={c.assumed ? 'You didn’t say when, so this year is used' : undefined}>
                    {c.text}{c.assumed ? ' (assumed)' : ''}
                  </span>
                ))}
              </div>
            </div>
            <div className="row-actions">
              {canPin && dashboardId && <button onClick={pin} disabled={pinning}>{pinning ? 'Pinning…' : 'Pin to this dashboard'}</button>}
              <button className="ghost" onClick={() => { setAnswer(null); setText(''); }}>Clear</button>
            </div>
          </div>
          {data ? <TileBody kind={kindFor(answer.spec)} data={data} /> : <p className="muted">Nothing matched.</p>}
          <p className="muted small">Not what you meant? Change a word, such as the period or “by customer”, and ask again.</p>
        </div>
      )}
    </section>
  );
}
