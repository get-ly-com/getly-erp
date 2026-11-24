import Head from 'next/head';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useRef, useState } from 'react';
import { celebrate } from '@/components/Celebrate';
import Icon from '@/components/Icon';
import { addDays, dayLabel } from '@/components/SchedulerNav';
import Skeleton from '@/components/Skeleton';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import p from '@/styles/public.module.css';

// Public page for booking a site visit with a field service company. No sign-in. It follows /book/[key]
// but talks to the field booking functions directly, like the public estimate page does.
const KEY = /^[0-9a-f]{24}$/;
const WINDOW = 7;
const failure = (err: any) => (err?.code === 'P0001' ? err.message : 'Something went wrong. Please try again.');
const initial = (name: string) => (name || '?').trim().charAt(0).toUpperCase();

type Slot = { date: string; window: number; label: string; from: string; to: string; left: number };

export default function FieldBookingPage() {
  const router = useRouter();
  const key = typeof router.query.key === 'string' ? router.query.key : '';
  const [info, setInfo] = useState<any>(null);
  const [closed, setClosed] = useState(false);
  const [typeId, setTypeId] = useState('');
  const [from, setFrom] = useState('');
  const [slots, setSlots] = useState<Slot[] | null>(null);
  const [slot, setSlot] = useState<Slot | null>(null);
  const [picked, setPicked] = useState('');
  const [form, setForm] = useState({ name: '', phone: '', email: '', address: '', problem: '', website: '' });
  const [done, setDone] = useState<any>(null);
  const [error, setError] = useState('');
  const tick = useRef<HTMLDivElement>(null);
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (!router.isReady) return;
    if (!KEY.test(key)) { setClosed(true); return; }
    getSupabase().schema('field').rpc('booking_page', { p_key: key }).then(({ data, error: err }) => {
      if (err || !data) { setClosed(true); return; }
      const result = data as any;
      setInfo(result);
      setFrom(result.today);
      if (result.job_types.length === 1) setTypeId(result.job_types[0].id);
    });
  }, [router.isReady, key]);

  const needsType = (info?.job_types || []).length > 0;
  const type = (info?.job_types || []).find((row: any) => row.id === typeId);
  const ready = !!info && (!needsType || !!type);
  const lastDay = info ? addDays(info.today, info.max_days_ahead) : '';

  const loadSlots = () => {
    setSlots(null);
    getSupabase().schema('field').rpc('booking_slots', { p_key: key, p_from: from, p_days: WINDOW }).then(({ data, error: err }) => {
      if (err) { setSlots([]); setError(failure(err)); } else setSlots((data as Slot[]) || []);
    });
  };
  useEffect(() => { if (ready && from) loadSlots(); }, [ready, from]);

  const byDay: Record<string, Slot[]> = {};
  for (const row of slots || []) (byDay[row.date] = byDay[row.date] || []).push(row);
  const windowDays = from ? Array.from({ length: WINDOW }, (_, n) => addDays(from, n)) : [];
  useEffect(() => {
    if (!slots) return setPicked('');
    setPicked((current) => (current && byDay[current] ? current : Object.keys(byDay).sort()[0] || ''));
  }, [slots]);

  useEffect(() => {
    if (done?.token) setTimeout(() => celebrate({ from: tick.current, pieces: 60 }), 260);
  }, [done]);

  const chooseType = (id: string) => { setTypeId(id); setSlot(null); setError(''); };
  const set = (name: keyof typeof form, value: string) => setForm((f) => ({ ...f, [name]: value }));

  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (!slot) return;
    return run(async () => {
      setError('');
      const { data, error: err } = await getSupabase().schema('field').rpc('booking_request', {
        p_key: key,
        p_data: { ...form, job_type_id: typeId || null, date: slot.date, window: String(slot.window) }
      });
      if (err) {
        const message = failure(err);
        setError(message);
        if (/no longer free|not available/i.test(message)) { setSlot(null); loadSlots(); }
        return;
      }
      setDone(data);
    });
  };

  const stepNames = [...((info?.job_types || []).length > 1 ? ['What you need'] : []), 'Day and time', 'Your details'];
  const stepNow = !ready ? 0 : !slot ? stepNames.length - 2 : stepNames.length - 1;

  return (
    <div className={p.page}>
      <Head><title>{info ? `Book a visit with ${info.company}` : 'Book a visit'}</title><meta name="robots" content="noindex" /></Head>
      <div className={done ? p.narrow : p.wrap}>
        {closed && (
          <div className={`${p.panel} ${p.message}`}>
            <div className="empty-state">
              <div className="empty-art" aria-hidden="true"><span className="empty-ring" /><Icon name="scheduler" size={24} /></div>
              <h3>This booking page is not available</h3>
              <p>The link may have changed. Please ask the company for a new one.</p>
            </div>
          </div>
        )}

        {!info && !closed && (
          <div className={p.panel} role="status" aria-label="Loading">
            <div className={p.split}>
              <div className={p.side}><Skeleton width={40} height={40} radius={12} /><Skeleton width="70%" height={26} /><Skeleton width="90%" /></div>
              <div className={p.main}><Skeleton width="40%" height={20} /><Skeleton height={72} radius={12} /><Skeleton height={72} radius={12} /></div>
            </div>
          </div>
        )}

        {done && (
          <div className={p.panel}>
            {done.token ? (
              <div className={p.done}>
                <div className={p.tick} ref={tick} aria-hidden="true"><svg viewBox="0 0 24 24"><path d="M5 12.5l4.5 4.5L19 7.5" /></svg></div>
                <h1>Your visit is requested</h1>
                <p>Thanks{done.name ? `, ${String(done.name).split(' ')[0]}` : ''}. {done.company} will confirm the technician and time.</p>
                <dl className={p.summary}>
                  <div><dt>What</dt><dd><strong>{done.title}</strong> ({done.number})</dd></div>
                  <div><dt>When</dt><dd>{dayLabel(done.date, true)}, {done.label}<br /><span className="muted">Arrival between {done.from} and {done.to}, {done.time_zone}</span></dd></div>
                </dl>
                <div className={p.keep}>
                  <p><strong>Save this link.</strong> {done.emailed ? 'We have also emailed it to you. ' : ''}It shows when your technician is on the way and what was done:</p>
                  <p><Link href={`/job/${done.token}`}>Follow my visit</Link></p>
                </div>
              </div>
            ) : <div className={p.done}><h1>Thank you</h1></div>}
          </div>
        )}

        {info && !done && (
          <div className={p.panel}>
            <div className={p.split}>
              <aside className={p.side}>
                <div className={p.logo} aria-hidden="true">{initial(info.company)}</div>
                <div>
                  <p className="muted small" style={{ margin: 0 }}>{info.company}</p>
                  <h1>{type ? type.name : 'Book a visit'}</h1>
                </div>
                {info.welcome && <p style={{ whiteSpace: 'pre-wrap', margin: 0 }}>{info.welcome}</p>}
                <ul className={p.facts}>
                  {type?.duration_minutes && <li><Icon name="clock" size={16} /><span>About <strong>{type.duration_minutes} min</strong> on site</span></li>}
                  <li><Icon name="company" size={16} /><span>We come to you</span></li>
                  {slot && <li><Icon name="scheduler" size={16} /><span><strong>{dayLabel(slot.date, true)}</strong><br />{slot.label}, {slot.from} to {slot.to}</span></li>}
                  <li><Icon name="monitor" size={16} /><span>Times in {info.time_zone}</span></li>
                </ul>
                {type && info.job_types.length > 1 && (
                  <button type="button" className="ghost small" style={{ justifySelf: 'start' }} onClick={() => chooseType('')}>
                    <Icon name="chevron-left" size={14} />Something else
                  </button>
                )}
              </aside>

              <section className={p.main}>
                <ol className={p.steps} aria-label="Steps">
                  {stepNames.map((name, n) => (
                    <li key={name} className={n === stepNow ? p.now : n < stepNow ? p.past : ''} aria-current={n === stepNow ? 'step' : undefined}>
                      <i>{n < stepNow ? <Icon name="check" size={12} strokeWidth={2.5} /> : n + 1}</i>{name}
                    </li>
                  ))}
                </ol>

                {!ready && (
                  <>
                    <h2>What do you need help with?</h2>
                    <div className={p.services}>
                      {info.job_types.map((row: any) => (
                        <button key={row.id} type="button" className={p.service} onClick={() => chooseType(row.id)}>
                          <strong>{row.name}</strong>
                          {row.duration_minutes ? <span>About {row.duration_minutes} min on site</span> : null}
                          <Icon name="chevron-right" size={18} />
                        </button>
                      ))}
                    </div>
                  </>
                )}

                {ready && !slot && (
                  <>
                    <h2>Pick a day and arrival time</h2>
                    <div className={p.weekHead}>
                      <strong>{windowDays.length ? new Date(`${from}T00:00:00Z`).toLocaleDateString(undefined, { timeZone: 'UTC', month: 'long', year: 'numeric' }) : ''}</strong>
                      <div className="row-actions">
                        <button type="button" className="icon-button" aria-label="Earlier days" disabled={from <= info.today}
                          onClick={() => setFrom(addDays(from, -WINDOW) < info.today ? info.today : addDays(from, -WINDOW))}><Icon name="chevron-left" size={18} /></button>
                        <button type="button" className="icon-button" aria-label="Later days" disabled={addDays(from, WINDOW) > lastDay}
                          onClick={() => setFrom(addDays(from, WINDOW))}><Icon name="chevron-right" size={18} /></button>
                      </div>
                    </div>
                    <div className={p.dates} role="group" aria-label="Days">
                      {windowDays.map((date) => {
                        const label = new Date(`${date}T00:00:00Z`);
                        const free = (byDay[date] || []).length;
                        return (
                          <button key={date} type="button" className={`${p.date} ${picked === date ? p.picked : ''}`}
                            disabled={slots === null || !free || date > lastDay} aria-pressed={picked === date}
                            aria-label={`${dayLabel(date, true)}, ${free ? `${free} arrival times free` : 'no free times'}`}
                            onClick={() => setPicked(date)}>
                            <small>{label.toLocaleDateString(undefined, { timeZone: 'UTC', weekday: 'short' })}</small>
                            <strong>{label.getUTCDate()}</strong>
                            <em>{slots === null ? ' ' : free ? `${free} free` : 'Full'}</em>
                          </button>
                        );
                      })}
                    </div>
                    {slots === null && <div className={p.times} aria-busy="true">{Array.from({ length: 4 }, (_, n) => <Skeleton key={n} height={42} radius={8} />)}</div>}
                    {slots?.length === 0 && <p className="muted" style={{ margin: 0 }}>No free times in these days. Try the next week with the arrow above.</p>}
                    {picked && byDay[picked] && (
                      <div>
                        <p className="muted small" style={{ marginBottom: 8 }}>{dayLabel(picked, true)}</p>
                        <div className={p.times}>
                          {byDay[picked].map((row) => (
                            <button type="button" className={p.time} key={`${row.date}-${row.window}`} onClick={() => setSlot(row)}>
                              {row.label}<small>{row.from} to {row.to}</small>
                            </button>
                          ))}
                        </div>
                      </div>
                    )}
                  </>
                )}

                {slot && (
                  <form onSubmit={submit} className={p.form}>
                    <h2>Your details</h2>
                    <div className={p.chosen}>
                      <span>
                        <strong>{dayLabel(slot.date, true)}, {slot.label}</strong>
                        <span className="muted small">Arrival between {slot.from} and {slot.to}, {info.time_zone}</span>
                      </span>
                      <button type="button" className="small" onClick={() => setSlot(null)}>Change time</button>
                    </div>
                    <div className="form-grid">
                      <label>Your name<input required maxLength={200} autoComplete="name" value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
                      <label>Phone<input required maxLength={40} autoComplete="tel" inputMode="tel" value={form.phone} onChange={(e) => set('phone', e.target.value)} /></label>
                    </div>
                    <label>Email (optional, for your confirmation)<input type="email" maxLength={254} autoComplete="email" value={form.email} onChange={(e) => set('email', e.target.value)} /></label>
                    <label>Address for the visit<textarea required rows={2} maxLength={500} autoComplete="street-address" value={form.address} onChange={(e) => set('address', e.target.value)} /></label>
                    <label>What is the problem? (optional)<textarea rows={3} maxLength={2000} value={form.problem} onChange={(e) => set('problem', e.target.value)} placeholder="For example: the boiler makes a banging noise and there is no hot water" /></label>
                    <label className="trap" aria-hidden="true">Website<input tabIndex={-1} autoComplete="off" value={form.website} onChange={(e) => set('website', e.target.value)} /></label>
                    {error && <p className="error">{error}</p>}
                    <button className="primary" disabled={busy}>{busy ? 'Booking…' : `Request ${slot.label.toLowerCase()} on ${dayLabel(slot.date)}`}</button>
                  </form>
                )}
                {!slot && error && <p className="error">{error}</p>}
              </section>
            </div>
          </div>
        )}

        {(info || done) && (
          <p className={p.foot}><Icon name="paid" size={14} />Booking with {info?.company || done?.company || 'the company'}</p>
        )}
      </div>
    </div>
  );
}
