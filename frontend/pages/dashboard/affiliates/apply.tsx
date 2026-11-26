import ErrorNotice from '@/components/ErrorNotice';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import useSubmit from '@/lib/useSubmit';

export default function ApplyAffiliate() {
  return <AppShell><ApplyAffiliateApp /></AppShell>;
}

function ApplyAffiliateApp() {
  const [name, setName] = useState('');
  const [email, setEmail] = useState('');
  const [phone, setPhone] = useState('');
  const [notes, setNotes] = useState('');
  const [loading, setLoading] = useState(true);
  const [applied, setApplied] = useState(false);
  const { busy, run: once } = useSubmit();

  useEffect(() => {
    // Check if user is already an affiliate
    const checkStatus = async () => {
      try {
        const res = await fetch('/api/market/affiliates', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ action: 'list' }),
        });
        if (res.ok) {
          setApplied(true);
        }
      } catch (err) {
        // Not an affiliate yet
      } finally {
        setLoading(false);
      }
    };
    checkStatus();
  }, []);

  const submit = (e: FormEvent) =>
    once(async (e) => {
      e.preventDefault();
      if (!name || !email) {
        toast.error('Name and email are required');
        return;
      }
      const res = await fetch('/api/market/affiliates', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          action: 'apply',
          name,
          email,
          phone: phone || null,
          notes: notes || null,
        }),
      });
      if (!res.ok) {
        const err = await res.json();
        throw new Error(err.error || 'Failed to apply');
      }
      setApplied(true);
      toast.success('Application submitted! We\'ll review it shortly.');
      setName('');
      setEmail('');
      setPhone('');
      setNotes('');
    });

  if (loading) {
    return (
      <div className="stack">
        <Skeleton width={280} height={28} />
        <Skeleton width="100%" height={300} />
      </div>
    );
  }

  if (applied) {
    return (
      <div className="stack">
        <div className="page-head">
          <div>
            <h1>Affiliate Program</h1>
          </div>
        </div>
        <div className="card">
          <div className="card-body center">
            <div style={{ fontSize: '3rem', marginBottom: '1rem' }}>✓</div>
            <h2>Application Submitted!</h2>
            <p>Thank you for your interest in our affiliate program. We'll review your application and get back to you soon.</p>
            <p style={{ color: 'var(--text-muted)' }}>Check your inbox for updates.</p>
          </div>
        </div>
      </div>
    );
  }

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Join Our Affiliate Program</h1>
          <p className="subtext">Earn commissions on every referral you send us</p>
        </div>
      </div>

      <div className="card">
        <div className="card-body">
          <form onSubmit={submit} className="form stack">
            <label>
              Full Name *
              <input
                type="text"
                value={name}
                onChange={(e) => setName(e.target.value)}
                placeholder="Your name"
                required
              />
            </label>

            <label>
              Email *
              <input
                type="email"
                value={email}
                onChange={(e) => setEmail(e.target.value)}
                placeholder="your@email.com"
                required
              />
            </label>

            <label>
              Phone Number
              <input
                type="tel"
                value={phone}
                onChange={(e) => setPhone(e.target.value)}
                placeholder="+1 (555) 000-0000"
              />
            </label>

            <label>
              Tell Us About Yourself
              <textarea
                value={notes}
                onChange={(e) => setNotes(e.target.value)}
                placeholder="What's your audience? How will you promote us?"
                maxLength={500}
                rows={4}
              />
              <small style={{ color: 'var(--text-muted)' }}>{notes.length}/500</small>
            </label>

            <div style={{ display: 'flex', gap: '1rem' }}>
              <button type="submit" disabled={busy} className="btn btn-primary">
                Apply Now
              </button>
              <button type="button" onClick={() => window.history.back()} className="btn btn-outline">
                Cancel
              </button>
            </div>
          </form>
        </div>
      </div>

      <section className="card">
        <div className="card-body">
          <h3>Program Details</h3>
          <ul style={{ listStyle: 'none', paddingLeft: 0 }}>
            <li style={{ padding: '0.5rem 0' }}>✓ Earn 10% commission on each referral</li>
            <li style={{ padding: '0.5rem 0' }}>✓ Payment on the 15th of each month</li>
            <li style={{ padding: '0.5rem 0' }}>✓ Unlimited earning potential</li>
            <li style={{ padding: '0.5rem 0' }}>✓ Dedicated support</li>
          </ul>
        </div>
      </section>
    </div>
  );
}
