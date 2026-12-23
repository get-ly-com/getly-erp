import Link from 'next/link';
import { useRouter } from 'next/router';
import { ReactNode, useCallback, useEffect, useState } from 'react';
import { BrandMark } from '@/components/BrandMark';
import EmptyState from '@/components/EmptyState';
import Skeleton from '@/components/Skeleton';
import { ALL_PRODUCTS, productFor } from '@/lib/nav';
import { getSupabase } from '@/lib/supabase';
import { GuestAccess, Over, overFrom, timeLeft, whyOver } from '@/lib/tempAccess';
import s from '@/styles/tempAccess.module.css';

// The frame around the app for someone on a temporary access link: only the areas they were given, the time left and
// a way out. It asks every 30 seconds whether the link is still on. The database checks every request regardless.
const RECHECK_MS = 30000;
const SOON_MS = 10 * 60000;

export default function GuestShell({ children }: { children: ReactNode }) {
  const router = useRouter();
  const [me, setMe] = useState<GuestAccess | null>(null);
  // 'again': the link is still on, but this sign-in isn't (a new PIN does that). 'lost': signed out, reason unknown
  const [over, setOver] = useState<Over>('');
  // The visitor's clock can be wrong, so time is counted from the server's
  const [skew, setSkew] = useState(0);
  const [now, setNow] = useState(() => Date.now());

  const check = useCallback(async () => {
    const { data, error } = await getSupabase().schema('public').rpc('temp_access_me');
    if (error) { const why = overFrom(error); if (why) setOver((was) => was || why); return; }
    if (!data || data.problem) { setOver('ended'); return; }
    setMe(data as GuestAccess);
    setSkew(new Date(data.now).getTime() - Date.now());
  }, []);

  useEffect(() => {
    check();
    const asks = setInterval(check, RECHECK_MS);
    const ticks = setInterval(() => setNow(Date.now()), 1000);
    return () => { clearInterval(asks); clearInterval(ticks); };
  }, [check]);

  const timeUp = Boolean(me && new Date(me.ends_at).getTime() <= now + skew);
  const ended = Boolean(over) || timeUp;
  const reason = whyOver(over, timeUp);
  useEffect(() => { if (ended) getSupabase().auth.signOut({ scope: 'local' }).catch(() => undefined); }, [ended]);

  // The path pattern only (never ids or search words) goes in the activity log
  useEffect(() => {
    if (!me || ended) return;
    getSupabase().schema('public').rpc('temp_access_page', { p_path: router.pathname }).then(() => undefined, () => undefined);
  }, [router.pathname, Boolean(me), ended]);

  const leave = async () => {
    await getSupabase().schema('public').rpc('temp_access_leave').then(() => undefined, () => undefined);
    await getSupabase().auth.signOut({ scope: 'local' });
    window.location.replace('/temp-access?left=1');
  };

  if (reason === 'again') {
    return <div className="auth"><div className="card auth-card"><h1>Open your link again</h1><p className="muted">The company changed something about your access, such as its PIN.</p></div></div>;
  }
  if (reason === 'lost') {
    return <div className="auth"><div className="card auth-card"><h1>You’re signed out</h1><p className="muted">Your access has ended or changed. Open your link again to check.</p></div></div>;
  }
  if (reason === 'ended') {
    return <div className="auth"><div className="card auth-card"><h1>Access ended</h1><p className="muted">Your temporary access has finished. Ask the person who sent you the link if you need more time.</p></div></div>;
  }
  if (!me) return <div className={s.guest}><main><Skeleton height={220} /></main></div>;

  const left = new Date(me.ends_at).getTime() - now - skew;
  const current = productFor(router.pathname);
  const allowed = me.areas.some((a) => a.key === current?.key);
  const first = ALL_PRODUCTS.find((p) => p.key === me.areas[0]?.key);

  return (
    <div className={s.guest}>
      <header className={s.bar}>
        <BrandMark size={22} />
        <strong>{me.company}</strong>
        <nav aria-label="Areas">
          {me.areas.map((a) => {
            const product = ALL_PRODUCTS.find((p) => p.key === a.key);
            return product && <Link key={a.key} href={product.path} aria-current={current?.key === a.key ? 'page' : undefined}>{a.name}</Link>;
          })}
        </nav>
        <span className={left < SOON_MS ? `${s.left} ${s.soon}` : s.left}>{me.level === 'view' ? 'Look only · ' : ''}{timeLeft(me.ends_at, now + skew)}</span>
        <button type="button" className="small" onClick={leave}>Leave</button>
      </header>
      <main id="main" tabIndex={-1} className={me.level === 'view' ? 'page read-only' : 'page'}>
        {me.blocked ? <EmptyState icon="info" title="This company's sign-in rules stop this link" line={me.blocked} />
          : allowed ? children
            : <EmptyState icon="info" title="This page isn't part of your access" line="Use the areas at the top."
                action={first ? { label: `Open ${me.areas[0].name}`, href: first.path } : undefined} />}
      </main>
    </div>
  );
}
