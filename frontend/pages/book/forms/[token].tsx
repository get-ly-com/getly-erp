import Head from 'next/head';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import { BookingForms } from '@/components/WaiverSign';
import { getSupabase } from '@/lib/supabase';
import p from '@/styles/public.module.css';

// Public page a client opens from their booking link (or the email sent after booking) to sign the waivers and
// intake forms their booking needs. No sign-in: the booking link is the key, and it only shows this booking's forms.
export default function SignBookingForms() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [info, setInfo] = useState<any>(null);
  const [missing, setMissing] = useState(false);

  useEffect(() => {
    if (!token) return;
    getSupabase().rpc('booking_forms', { p_token: token }).then(({ data, error }) => {
      if (error || !data) setMissing(true); else setInfo(data);
    });
  }, [token]);

  return (
    <div className={p.page}>
      <Head><title>{info ? `Forms for ${info.company}` : 'Sign your forms'}</title><meta name="robots" content="noindex" /></Head>
      <div className={p.narrow}>
        <div className={p.panel}>
          {missing && (
            <div className="empty-state">
              <div className="empty-art" aria-hidden="true"><span className="empty-ring" /><Icon name="scheduler" size={24} /></div>
              <h3>This link is not available</h3>
              <p>Please check the link in your booking confirmation, or ask the company for a new one.</p>
            </div>
          )}
          {!info && !missing && <div role="status" aria-label="Loading" className="stack"><Skeleton width="60%" height={26} /><Skeleton height={90} radius={12} /></div>}
          {info && (
            <div className="stack">
              <div>
                <p className="muted small" style={{ margin: 0 }}>{info.company}</p>
                <h1 style={{ margin: '4px 0' }}>{info.service}</h1>
                <p className="muted" style={{ margin: 0 }}>{info.when}{info.name ? `, booked for ${info.name}` : ''}</p>
              </div>
              {info.forms.length === 0
                ? <p>This booking does not need any forms. Nothing to do here.</p>
                : <BookingForms token={token} />}
              <p className="muted small" style={{ margin: 0 }}><Link href={`/book/cancel/${token}`}>Manage your booking</Link></p>
            </div>
          )}
        </div>
        {info && <p className={p.foot}><Icon name="paid" size={14} />Booking with {info.company}</p>}
      </div>
    </div>
  );
}
