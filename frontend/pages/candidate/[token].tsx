import Head from 'next/head';
import { FormEvent, useState } from 'react';
import { fmtDate, publicRpc, usePublicData } from '@/components/PublicPage';
import Skeleton from '@/components/Skeleton';
import type { CandidateInterview } from '@/lib/candidateCalendar';
import useSubmit from '@/lib/useSubmit';
import p from '@/styles/public.module.css';
import s from '@/styles/candidate.module.css';

// A candidate's private page (9210): where their application is, their interviews, and their offer. No sign-in.

type Offer = { id: string; status: 'sent' | 'accepted' | 'declined'; letter: string; start_date: string; decided_at: string | null };
type Status = {
  company: string; job: string; name: string; applied_at: string;
  stage: 'applied' | 'screening' | 'interview' | 'offer' | 'hired' | 'rejected' | 'no_update';
  interviews: CandidateInterview[]; offer: Offer | null;
};

const STEPS = [
  { key: 'applied', label: 'Applied' }, { key: 'screening', label: 'In review' }, { key: 'interview', label: 'Interview' },
  { key: 'offer', label: 'Offer' }, { key: 'hired', label: 'Hired' }
];
const HOW = { video: 'Video call', phone: 'Phone call', on_site: 'In person' };
const when = (value: string) => new Date(value).toLocaleString(undefined, { dateStyle: 'full', timeStyle: 'short' });

const headline = (data: Status): string => {
  switch (data.stage) {
    case 'applied': return 'Your application has arrived. The hiring team will read it.';
    case 'screening': return `${data.company} is reviewing your application.`;
    case 'interview': return data.interviews.some((row) => row.status === 'scheduled') ? 'You have an interview coming up.' : 'You are at the interview stage.';
    case 'offer': return data.offer?.status === 'sent' ? `${data.company} has made you an offer.` : data.offer?.status === 'accepted' ? 'You accepted the offer.'
      : data.offer?.status === 'declined' ? 'You declined the offer.' : 'You are at the offer stage.';
    case 'hired': return `Welcome to ${data.company}.`;
    case 'rejected': return `${data.company} has decided not to move forward with your application. Thank you for your interest.`;
    default: return `There is no update to show here. If you have a question, please contact ${data.company}.`;
  }
};

export default function CandidatePage() {
  const { token, data, error, reload } = usePublicData<Status>('candidate_status');
  const step = data ? STEPS.findIndex((row) => row.key === data.stage) : -1;
  return (
    <div className={p.page}>
      <Head>
        <title>{data ? `${data.job} at ${data.company}` : 'Your application'}</title>
        <meta name="robots" content="noindex" />
        <meta name="referrer" content="no-referrer" />
      </Head>
      <main className={p.wrap} style={{ maxWidth: 760 }}>
        {!data && error && (
          <div className={p.panel}><div className={p.formBody}><h1>This page isn’t available</h1><p>{error}</p>
            <button onClick={reload}>Try again</button></div></div>
        )}
        {!data && !error && (
          <div className={p.panel} role="status" aria-label="Loading"><div className={p.formBody}><Skeleton width="60%" height={28} /><Skeleton height={120} radius={12} /></div></div>
        )}
        {data && (
          <>
            <div className={p.brand}>
              <div className={p.logo} aria-hidden="true">{data.company.trim().charAt(0).toUpperCase()}</div>
              <div><div className={p.brandName}>{data.company}</div><div className={p.brandLine}>Application from {data.name}, {fmtDate(data.applied_at)}</div></div>
            </div>
            <div className={p.panel}>
              <div className={p.formHead}><h1>{data.job}</h1><p>{headline(data)}</p></div>
              <div className={`${p.formBody} ${s.body}`}>
                {step >= 0 && (
                  <ol className={s.steps}>
                    {STEPS.map((row, index) => (
                      <li key={row.key} className={index <= step ? s.reached : undefined} aria-current={index === step ? 'step' : undefined}>{row.label}</li>
                    ))}
                  </ol>
                )}
                {data.interviews.length > 0 && <Interviews token={token} rows={data.interviews} />}
                {data.offer && <OfferSection token={token} company={data.company} offer={data.offer} onDone={reload} />}
                <p className="muted small">This page is only for you. Anyone with the link can see it{data.offer?.status === 'sent' ? ' and answer the offer' : ''}, so please don’t share it.</p>
              </div>
            </div>
          </>
        )}
      </main>
    </div>
  );
}

function Interviews({ token, rows }: { token: string; rows: CandidateInterview[] }) {
  return (
    <section className={s.section}>
      <h2>Interviews</h2>
      {rows.map((row) => (
        <div key={row.id} className={s.item}>
          <strong className={row.status === 'cancelled' ? s.cancelled : undefined}>{when(row.starts_at)}</strong>
          <span className="muted">{row.status === 'cancelled' ? 'Cancelled' : `${HOW[row.kind]}, ${row.minutes} minutes. Shown in your time zone.`}</span>
          {row.status === 'scheduled' && (
            <>
              {row.place && row.kind !== 'video' && <span>{row.kind === 'phone' ? 'Phone number: ' : 'Where: '}{row.place}</span>}
              <div className={s.actions}>
                {row.kind === 'video' && row.place && <a className="button primary" href={row.place} target="_blank" rel="noopener noreferrer">Join video call</a>}
                <a className="button" href={`/api/candidate/${token}.ics?interview=${row.id}`}>Add to calendar</a>
              </div>
            </>
          )}
        </div>
      ))}
    </section>
  );
}

function OfferSection({ token, company, offer, onDone }: { token: string; company: string; offer: Offer; onDone: () => Promise<void> }) {
  const [name, setName] = useState('');
  const [declining, setDeclining] = useState(false);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const answer = (accept: boolean) => run(async () => {
    setError('');
    try {
      await publicRpc('candidate_answer_offer', { p_token: token, p_offer: offer.id, p_accept: accept, p_name: accept ? name : null });
      await onDone();
    } catch (err: any) {
      setError(err.message);
    }
  });
  return (
    <section className={s.section}>
      <h2>Your offer</h2>
      <pre className={s.letter}>{offer.letter}</pre>
      {offer.status !== 'sent' ? (
        <p role="status">{offer.status === 'accepted' ? `You accepted this offer on ${fmtDate(offer.decided_at)}. ${company} will contact you about your first day, ${fmtDate(offer.start_date)}.`
          : `You declined this offer on ${fmtDate(offer.decided_at)}.`}</p>
      ) : declining ? (
        <div className={s.item}>
          <strong>Decline this offer?</strong>
          <span className="muted">You can’t change this answer here afterwards.</span>
          <div className={s.actions}>
            <button className="danger" disabled={busy} onClick={() => answer(false)}>{busy ? 'Sending…' : 'Yes, decline'}</button>
            <button disabled={busy} onClick={() => setDeclining(false)}>Go back</button>
          </div>
        </div>
      ) : (
        <form className={s.item} onSubmit={(event: FormEvent) => { event.preventDefault(); answer(true); }}>
          <label>Type your full name to accept
            <input required minLength={2} maxLength={200} autoComplete="name" value={name} onChange={(e) => setName(e.target.value)} /></label>
          <div className={s.actions}>
            <button className="primary" disabled={busy}>{busy ? 'Sending…' : 'Accept offer'}</button>
            <button type="button" disabled={busy} onClick={() => setDeclining(true)}>Decline</button>
          </div>
        </form>
      )}
      {error && <p className="error" role="alert">{error}</p>}
    </section>
  );
}
