import dynamic from 'next/dynamic';
import Head from 'next/head';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import Skeleton from '@/components/Skeleton';
import s from '@/styles/meetingRoom.module.css';

// Public guest page for a Getly meeting: app.erpjoy.com/meet/<code>. Outside the app shell, no account,
// nothing to download. The guest types their name on the check-in screen; the token route checks the
// code with the database (it learns only the room name) and signs a short-lived guest token.
// It must not touch sign-in or the company choice.

const GetlyRoom = dynamic(() => import('@/components/meetings/GetlyRoom'), { ssr: false, loading: () => <Skeleton height={420} radius={16} /> });

const CODE = /^[A-Za-z0-9_-]{24}$/;

export default function GuestMeeting() {
  const router = useRouter();
  const code = typeof router.query.code === 'string' ? router.query.code : '';
  const [on, setOn] = useState<boolean | null>(null);

  useEffect(() => {
    fetch('/api/meetings/token').then((r) => r.json()).then((j) => setOn(!!j?.livekit)).catch(() => setOn(false));
  }, []);

  const bad = router.isReady && !CODE.test(code);

  return (
    <main className={s.public}>
      <Head>
        <title>Getly Meetings</title>
        <meta name="robots" content="noindex, nofollow" />
        <meta name="referrer" content="no-referrer" />
      </Head>
      <div className={s.bar}>
        <div className={s.brand}>
          <span className={s.brandMark} aria-hidden="true">G</span>
          <div>
            <h1 className={s.title}>Getly Meetings</h1>
            <span className="muted small">You’re joining as a guest. No account or download needed.</span>
          </div>
        </div>
      </div>
      {bad && <Message title="This meeting link isn’t right" line="Check you copied the whole link, or ask the person who invited you to send it again." />}
      {!bad && on === false && <Message title="This meeting can’t be joined here yet" line="Ask the person who invited you for the meeting’s other link." />}
      {!bad && on === null && <Skeleton height={420} radius={16} />}
      {!bad && on && router.isReady && (
        <GetlyRoom
          askName
          getToken={async (name) => {
            const response = await fetch('/api/meetings/token', {
              method: 'POST',
              headers: { 'Content-Type': 'application/json' },
              body: JSON.stringify({ code, name })
            });
            const json = await response.json().catch(() => null);
            if (response.status === 429) throw new Error('Too many tries. Please wait a minute and try again.');
            if (!response.ok || !json?.token) throw new Error(json?.error || 'We couldn’t get you into the call. Please try again.');
            return { url: json.url, token: json.token };
          }}
        />
      )}
    </main>
  );
}

function Message({ title, line }: { title: string; line: string }) {
  return (
    <div className={s.ended} role="status">
      <h2 style={{ margin: 0 }}>{title}</h2>
      <p className="muted" style={{ margin: 0 }}>{line}</p>
    </div>
  );
}
