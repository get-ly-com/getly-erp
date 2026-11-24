import Head from 'next/head';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import p from '@/styles/public.module.css';

// Public, so it can be shared or linked from a website. It must not touch sign-in or the company choice.
// The page and the sign-up go straight to the database's public functions (marketing.event_page and
// marketing.event_register), found by the event's private key, the same way as landing pages.

type Question = { id: string; label: string; type: 'text' | 'long_text' | 'choice' | 'yes_no'; required?: boolean; options?: string[] };
type Ticket = { id: string; name: string; price: number; currency: string; sold_out: boolean };
type Info = {
  company: string; title: string; summary: string | null; description: string | null; format: 'in_person' | 'online' | 'hybrid';
  when: string; where: string; open: boolean; state: 'open' | 'closed' | 'finished' | 'cancelled'; full: boolean; waitlist: boolean;
  spots_left: number | null; questions: Question[]; tickets: Ticket[];
};

const FORMAT: Record<string, string> = { in_person: 'In person', online: 'Online', hybrid: 'In person or online' };
const CLOSED: Record<string, string> = {
  closed: 'Registration is closed for this event.',
  finished: 'This event has finished.',
  cancelled: 'This event has been cancelled.'
};
const price = (t: Ticket) => (Number(t.price) > 0 ? `${t.currency} ${Number(t.price).toFixed(2)}` : 'Free');

export default function PublicEvent() {
  const router = useRouter();
  const key = router.query.key as string | undefined;
  const [info, setInfo] = useState<Info | null>(null);
  const [missing, setMissing] = useState(false);
  const [form, setForm] = useState({ name: '', email: '', phone: '', website: '' });
  const [ticket, setTicket] = useState('');
  const [answers, setAnswers] = useState<Record<string, string>>({});
  const [news, setNews] = useState(false);
  const [done, setDone] = useState<{ status: string; code: string } | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (!key) return;
    getSupabase().schema('marketing').rpc('event_page', { p_key: key }).then(({ data, error: err }) => {
      if (err || !data) { setMissing(true); return; }
      const d = data as Info;
      setInfo(d);
      const free = d.tickets.filter((t) => !t.sold_out);
      if (d.tickets.length === 1) setTicket(d.tickets[0].id);
      else if (free.length === 1) setTicket(free[0].id);
    }, () => setMissing(true));
  }, [key]);

  const set = (field: string, value: string) => setForm({ ...form, [field]: value });
  const chosen = info?.tickets.find((t) => t.id === ticket);
  const goesToWaitlist = !!info && (info.full || !!chosen?.sold_out);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      setError('');
      // Real visitors never see the website box, so anything in it came from a bot
      if (form.website) { setDone({ status: 'registered', code: '' }); return; }
      if (info && info.tickets.length > 1 && !ticket) { setError('Choose a ticket'); return; }
      const { data, error: err } = await getSupabase().schema('marketing').rpc('event_register', {
        p_key: key,
        p_data: { name: form.name, email: form.email, phone: form.phone, ticket_id: ticket || null, answers, marketing_ok: news }
      });
      if (err) { setError(err.code === 'P0001' ? err.message : 'Could not register. Please try again.'); return; }
      setDone(data as { status: string; code: string });
    });
  };

  return (
    <div className={p.page}>
      <Head><title>{info ? `${info.title} · ${info.company}` : 'Event'}</title></Head>
      <div className={p.narrow}>
        {missing && (
          <div className={`${p.panel} ${p.message}`}>
            <div className="empty-state is-compact">
              <div className="empty-art" aria-hidden="true"><span className="empty-ring" /><Icon name="clock" size={20} /></div>
              <h3>This event is not available</h3>
              <p>The link may have changed. Please check with the organiser.</p>
            </div>
          </div>
        )}

        {!missing && !info && (
          <div className={p.panel} role="status" aria-label="Loading">
            <div className={p.formHead}><Skeleton width="55%" height={26} /><Skeleton width="80%" /></div>
            <div className={p.formBody} style={{ display: 'grid', gap: 14 }}>
              {[0, 1, 2].map((n) => <Skeleton key={n} height={36} radius={8} />)}
            </div>
          </div>
        )}

        {info && done && (
          <div className={p.panel}>
            <div className={p.done}>
              <div className={p.tick} aria-hidden="true"><svg viewBox="0 0 24 24"><path d="M5 12.5l4.5 4.5L19 7.5" /></svg></div>
              <h1>{done.status === 'waitlisted' ? 'You are on the waitlist' : 'You are registered'}</h1>
              <p>
                {done.status === 'waitlisted'
                  ? `${info.title} is full right now. If a place opens up we will register you and email you straight away.`
                  : `We have emailed your ticket for ${info.title}. ${info.when}.`}
              </p>
              {done.code && <p><Link className="button primary" href={`/event/ticket/${done.code}`}>View your ticket</Link></p>}
            </div>
          </div>
        )}

        {info && !done && (
          <div className={p.panel}>
            <div className={p.formHead}>
              <div className={p.brand} style={{ margin: 0 }}>
                <div className={p.logo} aria-hidden="true">{info.company.trim().charAt(0).toUpperCase()}</div>
                <div className={p.brandName}>{info.company}</div>
              </div>
              <h1 style={{ marginTop: 12 }}>{info.title}</h1>
              {info.summary && <p>{info.summary}</p>}
              <ul className="muted small" style={{ listStyle: 'none', padding: 0, margin: '12px 0 0', display: 'grid', gap: 4 }}>
                <li><Icon name="clock" size={14} /> {info.when}</li>
                <li><Icon name="company" size={14} /> {FORMAT[info.format]}: {info.where}</li>
                {info.spots_left !== null && info.open && <li><Icon name="contact" size={14} /> {info.spots_left > 0 ? `${info.spots_left} ${info.spots_left === 1 ? 'place' : 'places'} left` : 'Full'}</li>}
              </ul>
            </div>
            {info.description && <div className={p.formBody} style={{ whiteSpace: 'pre-wrap', paddingBottom: 0 }}>{info.description}</div>}

            {!info.open ? (
              <div className={p.formBody}><p className="muted" role="status">{CLOSED[info.state] || 'Registration is closed.'}</p></div>
            ) : info.full && !info.waitlist ? (
              <div className={p.formBody}><p className="muted" role="status">Sorry, this event is full.</p></div>
            ) : (
              <form onSubmit={submit} className={p.formBody} style={{ display: 'grid', gap: 14 }}>
                <h2 style={{ margin: 0, fontSize: 18 }}>Register</h2>
                {info.tickets.length > 1 && (
                  <fieldset style={{ border: 0, padding: 0, margin: 0, display: 'grid', gap: 8 }}>
                    <legend className="small" style={{ marginBottom: 6 }}>Ticket</legend>
                    {info.tickets.map((t) => (
                      <label key={t.id} style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
                        <input type="radio" name="ticket" value={t.id} checked={ticket === t.id} onChange={() => setTicket(t.id)} style={{ width: 'auto' }} />
                        <span><strong>{t.name}</strong> · {price(t)}{t.sold_out ? (info.waitlist ? ' · full, waitlist only' : ' · sold out') : ''}</span>
                      </label>
                    ))}
                  </fieldset>
                )}
                {info.tickets.length === 1 && <p className="small" style={{ margin: 0 }}>Ticket: <strong>{info.tickets[0].name}</strong> · {price(info.tickets[0])}</p>}
                <label>Your name<input required maxLength={200} autoComplete="name" value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
                <div className="form-grid">
                  <label>Email<input required type="email" maxLength={254} autoComplete="email" value={form.email} onChange={(e) => set('email', e.target.value)} /></label>
                  <label>Phone<input maxLength={40} autoComplete="tel" inputMode="tel" value={form.phone} onChange={(e) => set('phone', e.target.value)} /></label>
                </div>
                {info.questions.map((q) => {
                  const value = answers[q.id] || '';
                  const put = (v: string) => setAnswers({ ...answers, [q.id]: v });
                  const label = `${q.label}${q.required ? '' : ' (optional)'}`;
                  if (q.type === 'choice' || q.type === 'yes_no') {
                    const options = q.type === 'yes_no' ? ['Yes', 'No'] : q.options || [];
                    return (
                      <label key={q.id}>{label}
                        <select required={q.required} value={value} onChange={(e) => put(e.target.value)}>
                          <option value="">Choose</option>
                          {options.map((o) => <option key={o} value={o}>{o}</option>)}
                        </select>
                      </label>
                    );
                  }
                  return q.type === 'long_text'
                    ? <label key={q.id}>{label}<textarea rows={3} maxLength={1000} required={q.required} value={value} onChange={(e) => put(e.target.value)} /></label>
                    : <label key={q.id}>{label}<input maxLength={1000} required={q.required} value={value} onChange={(e) => put(e.target.value)} /></label>;
                })}
                <label style={{ display: 'flex', gap: 8, alignItems: 'flex-start' }}>
                  <input type="checkbox" checked={news} onChange={(e) => setNews(e.target.checked)} style={{ width: 'auto', marginTop: 4 }} />
                  <span className="small">Email me news and future events from {info.company}. You can unsubscribe at any time.</span>
                </label>
                <label className="trap" aria-hidden="true">Website<input tabIndex={-1} autoComplete="off" value={form.website} onChange={(e) => set('website', e.target.value)} /></label>
                {chosen && Number(chosen.price) > 0 && <p className="muted small" style={{ margin: 0 }}>Pay later: {info.company} will tell you how to pay {price(chosen)}.</p>}
                {error && <p className="error" role="alert">{error}</p>}
                <button disabled={busy} className={`primary ${p.payButton}`}>
                  {busy ? 'Sending…' : goesToWaitlist ? 'Join the waitlist' : 'Register'}
                </button>
              </form>
            )}
          </div>
        )}
      </div>
    </div>
  );
}
