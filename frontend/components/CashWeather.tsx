import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';
import s from '@/styles/cash-weather.module.css';

// Cash weather (5430): the 13-week cash forecast (1646) as weather, the first day cash runs short,
// and up to three moves, each run through the forecast so the gain shown is real, not guessed.
// Hides itself when the function is missing or the person can't see cash, so the page is unchanged.

type Weather = 'sun' | 'cloud' | 'rain' | 'storm';
type Path = { low: number; low_on: string | null; first_short: string | null; recover_on: string | null; short_now: boolean };
type Week = { week: number; start: string; end: string; low: number; closing: number; weather: Weather };
type Move = { kind: 'collect' | 'on_time' | 'delay'; title: string; detail: string; amount: number; count: number; gain: number; result: Path; link: string };
export type CashWeatherResult = {
  currency: string; opening_cash: number; min_cash: number; line: number; week_spend: number;
  base: Path; weeks: Week[]; moves: Move[]; all_moves: Path | null; gap: number; all_gap: number | null; notes: string[];
};

const LABEL: Record<Weather, string> = { sun: 'Sunny', cloud: 'Cloudy', rain: 'Rain', storm: 'Storm' };
const RANK: Weather[] = ['sun', 'cloud', 'rain', 'storm'];

const day = (v: string) => new Date(`${String(v).slice(0, 10)}T00:00:00`).toLocaleDateString(undefined, { day: 'numeric', month: 'short' });
const daysFromToday = (v: string) => {
  const t = new Date(); t.setHours(0, 0, 0, 0);
  return Math.round((new Date(`${v.slice(0, 10)}T00:00:00`).getTime() - t.getTime()) / 86400000);
};

export function loadCashWeather(): Promise<CashWeatherResult> {
  return rpc<CashWeatherResult>('analytics', 'cash_weather');
}

function Icon({ w }: { w: Weather }) {
  const sun = <circle cx="16" cy="14" r="6" fill="#f5b400" />;
  const cloud = <path d="M9 24h15a5 5 0 0 0 0-10 7 7 0 0 0-13-1 5 5 0 0 0-2 11z" fill={w === 'storm' ? '#5b6472' : '#9aa5b1'} />;
  return (
    <svg viewBox="0 0 32 32" role="img" aria-label={LABEL[w]}>
      {w === 'sun' && <>{sun}<g stroke="#f5b400" strokeWidth="2" strokeLinecap="round">
        <path d="M16 3v3M16 22v3M5 14h3M24 14h3M8 6l2 2M22 20l2 2M24 6l-2 2M10 20l-2 2" /></g></>}
      {w === 'cloud' && <><circle cx="21" cy="10" r="5" fill="#f5b400" />{cloud}</>}
      {w === 'rain' && <>{cloud}<g stroke="#2f7fd8" strokeWidth="2" strokeLinecap="round"><path d="M12 27l-1 3M17 27l-1 3M22 27l-1 3" /></g></>}
      {w === 'storm' && <>{cloud}<path d="M17 22l-4 6h4l-2 4 6-7h-4l2-3z" fill="#f5b400" /></>}
    </svg>
  );
}

function Headline({ r }: { r: CashWeatherResult }) {
  const cur = r.currency;
  const worst = r.weeks.reduce<Weather>((m, w) => (RANK.indexOf(w.weather) > RANK.indexOf(m) ? w.weather : m), 'sun');
  const lineText = r.line > 0 ? `your minimum of ${money(r.line, cur)}` : 'zero';
  let text: string;
  if (r.base.short_now) text = `Cash is already under ${lineText} today.`;
  else if (r.base.first_short) {
    const n = daysFromToday(r.base.first_short);
    text = `Cash drops under ${lineText} on ${day(r.base.first_short)}, in ${n} ${n === 1 ? 'day' : 'days'}.`;
  } else if (worst === 'cloud') text = 'No shortfall in 13 weeks, but some weeks have less than one week of spending in hand.';
  else text = 'Clear skies: cash stays comfortably above the line for the next 13 weeks.';
  return (
    <div className={s.head}>
      <div className={s.big}><Icon w={worst} /></div>
      <div>
        <p className={s.headline}>{text}</p>
        <p className={s.sub}>
          Lowest point {money(r.base.low, cur)}{r.base.low_on ? ` on ${day(r.base.low_on)}` : ' today'}
          {r.base.recover_on ? `, back above the line on ${day(r.base.recover_on)}` : ''}.
          {' '}Cash today {money(r.opening_cash, cur)}; you spend about {money(r.week_spend, cur)} a week.
        </p>
      </div>
    </div>
  );
}

function MoveRow({ m, r }: { m: Move; r: CashWeatherResult }) {
  const cur = r.currency;
  const clears = m.result.low >= r.line;
  const pct = r.gap > 0 ? Math.min(100, Math.round((m.gain / r.gap) * 100)) : 100;
  return (
    <li className={s.move}>
      <b>{m.title}</b>
      <span className="muted small">{m.detail}</span>
      <span>
        Lowest point goes from {money(r.base.low, cur)} to {money(m.result.low, cur)}
        {clears ? <span className={s.clears}>, and the shortfall is gone</span>
          : <span className={s.short}>, still {money(r.line - m.result.low, cur)} short</span>}
      </span>
      {r.gap > 0 && <div className={s.bar} title={`Covers ${pct}% of the shortfall`}><span style={{ width: `${pct}%` }} /></div>}
      <Link href={m.link} className="small">Open</Link>
    </li>
  );
}

export default function CashWeather() {
  const [r, setR] = useState<CashWeatherResult | null>(null);

  useEffect(() => {
    let live = true;
    loadCashWeather().then((x) => { if (live) setR(x); }).catch(() => { if (live) setR(null); });
    return () => { live = false; };
  }, []);

  if (!r || !r.weeks?.length) return null;
  const cur = r.currency;
  const trouble = r.gap > 0;

  return (
    <Card title={<><NewTag />Cash weather</>} aside={<span className="muted small">next 13 weeks</span>}>
      <Headline r={r} />
      <div className={s.strip}>
        {r.weeks.map((w) => (
          <div key={w.week} className={`${s.day} ${s[w.weather]}`} title={`${LABEL[w.weather]}: lowest ${money(w.low, cur)} in the week of ${day(w.start)}`}>
            {day(w.start)}
            <Icon w={w.weather} />
          </div>
        ))}
      </div>

      {trouble && r.moves.length > 0 && (
        <>
          <h4>Moves that fix it, best first</h4>
          <ul className={s.moves}>{r.moves.map((m) => <MoveRow key={m.kind} m={m} r={r} />)}</ul>
          {r.all_moves && (
            <div className={s.total}>
              All {r.moves.length} together: lowest point {money(r.all_moves.low, cur)}.{' '}
              {r.all_gap && r.all_gap > 0
                ? <span className={s.short}>Still {money(r.all_gap, cur)} short. Arrange a short-term facility or move money in before {day(r.base.first_short ?? r.weeks[0].start)}.</span>
                : <span className={s.clears}>That clears the shortfall.</span>}
            </div>
          )}
        </>
      )}
      {trouble && r.moves.length === 0 && (
        <p className={s.short}>
          None of the usual moves (chasing overdue invoices, getting paid on time, moving bills) changes the low point.
          You need {money(r.gap, cur)} more{r.base.first_short ? ` before ${day(r.base.first_short)}` : ' now'}: a short-term facility or money moved in.
        </p>
      )}

      {r.notes?.length > 0 && <p className="muted small">{r.notes.join(' ')}</p>}
      <p className="muted small">
        Sunny: a week or more of spending in hand. Cloudy: less than that. Rain: under your minimum cash. Storm: under zero.
        Built from your open invoices, bills, pay runs and recurring items; every fix is run through the same forecast.
      </p>
    </Card>
  );
}
