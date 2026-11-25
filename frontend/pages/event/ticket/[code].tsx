import Head from 'next/head';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { useCallback, useEffect, useMemo, useState } from 'react';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import { qrSvgPath } from '@/lib/qr';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import p from '@/styles/public.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Public: one person's ticket, found by its private code from the confirmation email. Shows the
// QR code staff scan (or type) at the door, the online link once registered, and lets them cancel.

type Ticket = {
  company: string; key: string; title: string; when: string; where: string; format: string; online_url: string | null;
  event_state: 'open' | 'finished' | 'cancelled'; name: string; status: 'registered' | 'waitlisted' | 'cancelled'; code: string;
  ticket: string | null; payment: string; amount: number; currency: string | null; checked_in: boolean; can_cancel: boolean;
};

const STATUS: Record<string, string> = { registered: 'Registered', waitlisted: 'On the waitlist', cancelled: 'Cancelled' };

export default function EventTicket() {
  const router = useRouter();
  const code = router.query.code as string | undefined;
  const [t, setT] = useState<Ticket | null>(null);
  const [missing, setMissing] = useState(false);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(() => {
    if (!code) return;
    getSupabase().schema('marketing').rpc('event_ticket', { p_code: code }).then(({ data, error: err }) => {
      if (err || !data) setMissing(true); else setT(data as Ticket);
    }, () => setMissing(true));
  }, [code]);
  useEffect(() => { load(); }, [load]);

  const qr = useMemo(() => { try { return t && t.status === 'registered' ? qrSvgPath(t.code) : null; } catch { return null; } }, [t]);

  const cancel = () => run(async () => {
    if (!(await confirmDialog('Cancel your registration? Your place goes to the next person on the waitlist.'))) return;
    setError('');
    const { error: err } = await getSupabase().schema('marketing').rpc('event_cancel', { p_code: code });
    if (err) { setError(err.code === 'P0001' ? err.message : 'Could not cancel. Please try again.'); return; }
    load();
  });

  return (
    <div className={p.page}>
      <Head><title>{t ? `Your ticket · ${t.title}` : 'Your ticket'}</title><meta name="robots" content="noindex" /></Head>
      <div className={p.narrow}>
        {missing && (
          <div className={`${p.panel} ${p.message}`}>
            <div className="empty-state is-compact">
              <div className="empty-art" aria-hidden="true"><span className="empty-ring" /><Icon name="clock" size={20} /></div>
              <h3>Ticket not found</h3>
              <p>Check the link in your confirmation email.</p>
            </div>
          </div>
        )}
        {!missing && !t && (
          <div className={p.panel} role="status" aria-label="Loading">
            <div className={p.formHead}><Skeleton width="55%" height={26} /><Skeleton width="80%" /></div>
            <div className={p.formBody}><Skeleton height={180} radius={8} /></div>
          </div>
        )}
        {t && (
          <div className={p.panel}>
            <div className={p.formHead}>
              <div className={p.brand} style={{ margin: 0 }}>
                <div className={p.logo} aria-hidden="true">{t.company.trim().charAt(0).toUpperCase()}</div>
                <div className={p.brandName}>{t.company}</div>
              </div>
              <h1 style={{ marginTop: 12 }}>{t.title}</h1>
              <p>{t.when}</p>
              <p className="muted small" style={{ margin: 0 }}>{t.where}</p>
            </div>
            <div className={p.formBody} style={{ display: 'grid', gap: 14, justifyItems: 'center', textAlign: 'center' }}>
              <div>
                <strong>{t.name}</strong>
                <div className="muted small">{STATUS[t.status]}{t.ticket ? ` · ${t.ticket}` : ''}{t.checked_in ? ' · Checked in' : ''}</div>
                {t.event_state === 'cancelled' && <div className="error small" role="status">This event has been cancelled.</div>}
              </div>
              {qr && t.format !== 'online' && (
                <div style={{ background: '#fff', padding: 12, borderRadius: 12, width: 200, maxWidth: '100%' }}>
                  <svg viewBox={`0 0 ${qr.size} ${qr.size}`} role="img" aria-label={`QR code for ticket ${t.code}`} shapeRendering="crispEdges" style={{ display: 'block', width: '100%' }}>
                    <path d={qr.path} fill="#000" />
                  </svg>
                </div>
              )}
              {t.status === 'registered' && <div className="small">Ticket code <strong style={{ letterSpacing: 1 }}>{t.code}</strong></div>}
              {t.online_url && t.event_state === 'open' && (
                <a className="button primary" href={t.online_url} target="_blank" rel="noreferrer noopener"><Icon name="external" size={14} /> Join online</a>
              )}
              {t.payment === 'at_door' && Number(t.amount) > 0 && t.status !== 'cancelled' && (
                <p className="muted small" style={{ margin: 0 }}>To pay: {t.currency} {Number(t.amount).toFixed(2)}. {t.company} will tell you how to pay.</p>
              )}
              {t.payment === 'paid' && <p className="muted small" style={{ margin: 0 }}>Paid. Thank you.</p>}
              {t.status === 'waitlisted' && <p className="muted small" style={{ margin: 0 }}>If a place opens up we will register you and email you straight away.</p>}
              {error && <p className="error" role="alert">{error}</p>}
              {t.can_cancel && <button className="ghost" disabled={busy} onClick={cancel}>{busy ? 'Cancelling…' : 'Cancel my registration'}</button>}
              {t.status === 'cancelled' && t.event_state === 'open' && <Link className="button" href={`/event/${t.key}`}>Register again</Link>}
            </div>
          </div>
        )}
      </div>
    </div>
  );
}
