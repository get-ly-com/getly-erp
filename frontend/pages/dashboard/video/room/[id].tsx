import dynamic from 'next/dynamic';
import Head from 'next/head';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import MeetingRoomPanel, { RoomInfo } from '@/components/meetings/MeetingRoomPanel';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';
import s from '@/styles/meetingRoom.module.css';

// A meeting's Getly call room, for signed-in members of its company. The token route checks
// membership in the database before it signs a call token. If the call room isn't switched on
// (no LiveKit keys on the server), this page sends people to the meeting's Jitsi link instead.

const GetlyRoom = dynamic(() => import('@/components/meetings/GetlyRoom'), { ssr: false, loading: () => <Skeleton height={420} radius={16} /> });

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

type Room = RoomInfo & { room: string; name: string; role: string; fallback_url: string | null; guest_link: null | { code: string; enabled: boolean; expires_at: string | null; active: boolean } };

async function askToken(meeting: string, name?: string) {
  const [{ data }, tenant] = await Promise.all([getSupabase().auth.getSession(), currentTenantId()]);
  const response = await fetch('/api/meetings/token', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${data.session?.access_token || ''}` },
    body: JSON.stringify({ tenant, meeting, name })
  });
  const json = await response.json().catch(() => null);
  return { status: response.status, json };
}

export default function MeetingRoomPage() {
  return <AppShell><RoomApp /></AppShell>;
}

function RoomApp() {
  const router = useRouter();
  const id = typeof router.query.id === 'string' ? router.query.id : '';
  const [room, setRoom] = useState<Room | null>(null);
  const [error, setError] = useState('');
  const [panel, setPanel] = useState(true);
  const [copied, setCopied] = useState(false);
  const { busy, run } = useSubmit();

  // One token request up front: it tells us the room is on, who we are and the meeting's times.
  // The call itself asks again on Join, so the token is fresh when it's used.
  useEffect(() => {
    if (!router.isReady) return;
    if (!UUID.test(id)) { setError('That meeting link isn’t right. Open the meeting from Meetings.'); return; }
    askToken(id).then(({ status, json }) => {
      if (status === 503 && json?.livekit === false) {
        // Not switched on: the meeting's own Jitsi link, exactly as before
        rpc<any[]>('scheduler', 'list_meetings', { p_past: false }).catch(() => [])
          .then((list) => {
            const m = (list || []).find((x: any) => x.id === id);
            if (m?.room_url) window.location.replace(m.room_url);
            else setError('Getly Meetings rooms aren’t switched on yet. Join from the meeting’s link in Meetings.');
          });
        return;
      }
      if (status === 404) { setError('This meeting wasn’t found in your company.'); return; }
      if (!json?.room) { setError(json?.error || 'The meeting room couldn’t be opened. Please try again.'); return; }
      setRoom(json.room);
    }).catch(() => setError('We couldn’t reach Getly. Check your internet connection and try again.'));
  }, [router.isReady, id]);

  const guestUrl = room?.guest_link?.code ? `${window.location.origin}/meet/${room.guest_link.code}` : '';

  const guestAction = (action: 'create' | 'reset' | 'off' | 'on') => run(async () => {
    if (action === 'reset' && !(await confirmDialog('Make a new guest link? The old link stops working at once, and guests already in the call stay in.'))) return;
    try {
      const link = await rpc<Room['guest_link']>('scheduler', 'set_meeting_guest_link', { p_meeting: id, p_action: action });
      setRoom((r) => (r ? { ...r, guest_link: link } : r));
      toast.success(action === 'off' ? 'Guest link turned off' : action === 'on' ? 'Guest link turned on' : action === 'reset' ? 'New guest link made' : 'Guest link ready');
    } catch (err: any) { toast.error('The guest link couldn’t be changed', { detail: err.message }); }
  });

  const copyGuest = async () => {
    if (!guestUrl) return;
    try {
      await navigator.clipboard.writeText(guestUrl);
      setCopied(true);
      setTimeout(() => setCopied(false), 2000);
    } catch { window.prompt('Copy this link', guestUrl); }
  };

  return (
    <div className={s.page}>
      <Head><title>{room ? `${room.title} · Getly Meetings` : 'Getly Meetings'}</title></Head>
      <div className={s.bar}>
        <div className={s.brand}>
          <span className={s.brandMark} aria-hidden="true">G</span>
          <div>
            <span className="muted small">Getly Meetings</span>
            <h1 className={s.title}>{room?.title || 'Meeting room'}</h1>
          </div>
        </div>
        {room && (
          <div className={s.row}>
            {room.guest_link?.active
              ? <button type="button" className="small" onClick={copyGuest} aria-label={copied ? 'Guest link copied' : 'Copy the guest link'}>
                  <Icon name={copied ? 'check' : 'copy'} size={14} />{copied ? 'Copied' : 'Copy guest link'}
                </button>
              : room.can_manage && !room.guest_link
                ? <button type="button" className="small" disabled={busy} onClick={() => guestAction('create')}><Icon name="copy" size={14} />Make a guest link</button>
                : room.guest_link && !room.guest_link.active
                  ? <span className="muted small">Guest link is off</span> : null}
            {room.can_manage && room.guest_link && (
              <>
                <button type="button" className="small ghost" disabled={busy} onClick={() => guestAction('reset')}>New guest link</button>
                <button type="button" className="small ghost" disabled={busy} onClick={() => guestAction(room.guest_link?.enabled ? 'off' : 'on')}>{room.guest_link.enabled ? 'Turn guest link off' : 'Turn guest link on'}</button>
              </>
            )}
            <button type="button" className="small ghost" aria-pressed={panel} onClick={() => setPanel((v) => !v)}>{panel ? 'Hide agenda' : 'Show agenda'}</button>
            {room.fallback_url && (
              <a className="button small ghost" href={room.fallback_url} target="_blank" rel="noopener noreferrer"
                title="For anyone who was sent the meeting's earlier Jitsi Meet link">Open the Jitsi link instead</a>
            )}
            <Link className="button small ghost" href="/dashboard/video">Back to Meetings</Link>
          </div>
        )}
      </div>

      {error && <ErrorNotice message={error} />}
      {!room && !error && <Skeleton height={420} radius={16} />}
      {room && (
        <div className={`${s.layout} ${panel ? s.withSide : ''}`}>
          <GetlyRoom
            defaultName={room.name}
            getToken={async (name) => {
              const { status, json } = await askToken(id, name);
              if (status === 503) throw new Error('Getly Meetings rooms were just switched off. Join from the meeting’s link in Meetings.');
              if (!json?.token) throw new Error(json?.error || 'We couldn’t get you into the call. Please try again.');
              return { url: json.url, token: json.token };
            }}
          />
          {panel && <MeetingRoomPanel meetingId={id} room={room} />}
        </div>
      )}
      {room?.guest_link?.active && room.can_manage && (
        <p className="muted small" style={{ margin: 0 }}>Anyone with the guest link can join while the meeting is on, from a browser, with no account. Make a new link if it was shared too widely.</p>
      )}
    </div>
  );
}
