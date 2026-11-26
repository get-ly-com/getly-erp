import ErrorNotice from '@/components/ErrorNotice';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import Icon from '@/components/Icon';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { money } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/partners.module.css';

export default function MyEarnings() {
  return <AppShell><MyEarningsApp /></AppShell>;
}

interface ReferralLink {
  id: string;
  token: string;
  url: string;
  clicks: number;
  conversions: number;
}

interface Dashboard {
  affiliate: {
    id: string;
    name: string;
    email: string;
    status: string;
    commission_rate: number;
  };
  earnings: {
    earned: number;
    pending: number;
    paid: number;
  };
  links: ReferralLink[];
}

function MyEarningsApp() {
  const [data, setData] = useState<Dashboard | null>(null);
  const [error, setError] = useState('');
  const [copiedToken, setCopiedToken] = useState('');
  const { busy, run: once } = useSubmit();

  const load = async () => {
    try {
      // Get current user's affiliate ID first
      const res = await fetch('/api/market/affiliates', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ action: 'list' }),
      });
      if (!res.ok) throw new Error('Failed to load');

      const affiliates = await res.json();
      if (!affiliates || affiliates.length === 0) {
        setError('You are not an affiliate yet');
        return;
      }

      const dash = await fetch('/api/market/affiliate-dashboard', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          action: 'get',
          affiliate_id: affiliates[0].id,
        }),
      });

      if (!dash.ok) throw new Error('Failed to load dashboard');
      setData(await dash.json());
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const copyToClipboard = (text: string, token: string) => {
    navigator.clipboard.writeText(text);
    setCopiedToken(token);
    setTimeout(() => setCopiedToken(''), 2000);
  };

  const createLink = () =>
    once(async () => {
      if (!data) return;
      const res = await fetch('/api/market/affiliate-links', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          action: 'create',
          affiliate_id: data.affiliate.id,
          utm_campaign: 'my-referral',
        }),
      });
      if (!res.ok) throw new Error('Failed to create link');
      toast.success('New referral link created');
      await load();
    });

  if (!data) {
    return error ? (
      <div className="stack">
        <div className="page-head">
          <div>
            <h1>My Earnings</h1>
          </div>
        </div>
        <ErrorNotice title="Dashboard didn't load" message={error} onRetry={load} />
      </div>
    ) : (
      <div className="stack" role="status" aria-label="Loading dashboard">
        <Skeleton width={280} height={28} />
        <SkeletonStats count={3} />
      </div>
    );
  }

  const { affiliate, earnings, links } = data;

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>My Earnings</h1>
          <p className="subtext">Track your referral commissions and earnings</p>
        </div>
      </div>

      <section className="card">
        <div className="card-body">
          <div className={s.stats}>
            <div className={s.stat}>
              <div className={s.label}>Commission Rate</div>
              <div className={s.value}>{affiliate.commission_rate}%</div>
            </div>
            <div className={s.stat}>
              <div className={s.label}>Earned</div>
              <div className={s.value}>{money(earnings.earned)}</div>
            </div>
            <div className={s.stat}>
              <div className={s.label}>Pending Payout</div>
              <div className={s.value}>{money(earnings.pending)}</div>
            </div>
            <div className={s.stat}>
              <div className={s.label}>Already Paid</div>
              <div className={s.value}>{money(earnings.paid)}</div>
            </div>
          </div>
        </div>
      </section>

      <section>
        <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: '1rem' }}>
          <h2>Your Referral Links</h2>
          <button onClick={createLink} disabled={busy} className="btn btn-primary btn-sm">
            <Icon name="plus" /> New Link
          </button>
        </div>

        {links && links.length > 0 ? (
          <div className={s.links}>
            {links.map((link) => (
              <div key={link.id} className={s.linkCard}>
                <div className={s.linkUrl}>
                  <code>{link.url}</code>
                  <button
                    onClick={() => copyToClipboard(link.url, link.token)}
                    className="btn btn-icon btn-sm"
                    title="Copy to clipboard"
                  >
                    <Icon name={copiedToken === link.token ? 'check' : 'copy'} />
                  </button>
                </div>
                <div className={s.linkStats}>
                  <div>
                    <span className={s.label}>Clicks:</span> {link.clicks}
                  </div>
                  <div>
                    <span className={s.label}>Conversions:</span> {link.conversions}
                  </div>
                </div>
              </div>
            ))}
          </div>
        ) : (
          <div className="empty-state">
            <p>No referral links yet. Create one to start earning!</p>
          </div>
        )}
      </section>
    </div>
  );
}
