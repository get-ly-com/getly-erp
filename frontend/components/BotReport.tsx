import { useEffect, useState } from 'react';
import { timeText } from '@/components/ChatNav';
import Stat from '@/components/ui/Stat';
import Segmented from '@/components/ui/Segmented';
import { rpc } from '@/lib/db';
import c from '@/styles/chat.module.css';

// How the website chat bot did over a period: chats it handled alone, chats that went to a person,
// the answers it used most and how visitors rated each kind. Counts only, no AI (chat.bot_report, 1611).
// Hides itself if the report isn't available yet, so the Answers page looks the same until then.
type Range = '7' | '30' | '90';
type TopAnswer = { id: string; question: string; uses: number; last_used: string; is_active: boolean };
type Report = {
  days: number; bot_enabled: boolean; conversations: number; bot_only: number; to_person: number;
  bot_helped_then_person: number; no_answer: number; bot_only_percent: number | null; bot_replies: number;
  missed_questions: number; rating_bot_only: number | null; rating_bot_only_count: number;
  rating_person: number | null; rating_person_count: number; top_answers: TopAnswer[];
  active_answers: number; unused_answers: number;
};

const plural = (n: number, one: string, many: string) => `${n} ${n === 1 ? one : many}`;
const rating = (value: number | null, count: number) => (count ? `${Number(value).toFixed(1)} / 5` : 'None yet');

export default function BotReport({ onEdit }: { onEdit?: (id: string) => void }) {
  const [days, setDays] = useState<Range>('30');
  const [report, setReport] = useState<Report | null>(null);
  const [hidden, setHidden] = useState(false);

  useEffect(() => {
    let live = true;
    rpc<Report>('chat', 'bot_report', { p_days: Number(days) })
      .then((data) => { if (live) setReport(data); })
      .catch(() => { if (live) setHidden(true); });
    return () => { live = false; };
  }, [days]);

  if (hidden || !report) return null;
  const total = Number(report.conversations || 0);
  const percent = report.bot_only_percent === null ? null : Number(report.bot_only_percent);

  return (
    <div className="card stack">
      <div className="section-head">
        <div>
          <h2>How the bot did</h2>
          <p className="muted">Chats started in the last {report.days} days where the visitor wrote something.</p>
        </div>
        <Segmented<Range> label="Period" value={days} onChange={setDays} size="sm"
          options={(['7', '30', '90'] as Range[]).map((value) => ({ value, label: `${value} days` }))} />
      </div>
      {!report.bot_enabled && <p className="muted small">The bot is off, so visitors only reach your team. Turn it on in Settings.</p>}
      {total === 0 ? (
        <p className="muted">No chats in this period yet.</p>
      ) : (
        <>
          <div className={c.statRow}>
            <Stat label="Handled by the bot alone" value={percent === null ? '-' : `${percent}%`}
              note={`${plural(Number(report.bot_only), 'chat', 'chats')} of ${total}`}
              tone={percent === null ? undefined : percent >= 50 ? 'good' : percent >= 20 ? undefined : 'warn'} />
            <Stat label="Went to a person" value={report.to_person}
              note={report.bot_helped_then_person ? `bot answered first in ${report.bot_helped_then_person}` : undefined} />
            <Stat label="No answer, no person" value={report.no_answer}
              tone={Number(report.no_answer) > 0 ? 'warn' : undefined} note="still waiting or left" />
            <Stat label="Bot replies" value={report.bot_replies}
              note={report.missed_questions ? `${plural(Number(report.missed_questions), 'question', 'questions')} missed` : undefined} />
            <Stat label="Rating, bot alone" value={rating(report.rating_bot_only, report.rating_bot_only_count)}
              note={report.rating_bot_only_count ? plural(report.rating_bot_only_count, 'rating', 'ratings') : undefined} />
            <Stat label="Rating, with a person" value={rating(report.rating_person, report.rating_person_count)}
              note={report.rating_person_count ? plural(report.rating_person_count, 'rating', 'ratings') : undefined} />
          </div>
          <p className="muted small">A chat counts as handled by the bot when it used one of your answers, the visitor did not ask
            for a person and nobody on your team replied.</p>
        </>
      )}
      {report.top_answers.length > 0 && (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Most used answers</th><th className="num">Times used</th><th>Last used</th>{onEdit && <th />}</tr></thead>
            <tbody>
              {report.top_answers.map((row) => (
                <tr key={row.id}>
                  <td className="wrap">{row.question}{!row.is_active && <span className="muted small"> (off)</span>}</td>
                  <td className="num">{row.uses}</td>
                  <td>{timeText(row.last_used)}</td>
                  {onEdit && <td><button className="ghost" onClick={() => onEdit(row.id)} aria-label={`Edit the answer to: ${row.question.slice(0, 80)}`}>Edit</button></td>}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {Number(report.unused_answers) > 0 && (
        <p className="muted small">{plural(Number(report.unused_answers), 'answer that is on was', 'answers that are on were')} not
          used in this period. Check their keywords match how visitors ask.</p>
      )}
    </div>
  );
}
