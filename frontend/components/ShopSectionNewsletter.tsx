import { useState } from 'react';
import { ShopSection } from '@/components/ShopSections';
import s from '@/styles/shopSections.module.css';

// Newsletter signup section for shop homepage
// Collects emails from shoppers and stores them via marketing.newsletter_signup RPC
export default function ShopSectionNewsletter({ sec, tenantId }: {
  sec: ShopSection;
  tenantId?: string;
}) {
  const [email, setEmail] = useState('');
  const [status, setStatus] = useState<'idle' | 'loading' | 'success'>('idle');

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!email || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) return;

    setStatus('loading');
    try {
      const response = await fetch('/api/shop/newsletter-signup', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          email,
          tenantId: tenantId || 'unknown'
        })
      });

      if (response.ok) {
        setStatus('success');
        setEmail('');
        // Reset success message after 3 seconds
        setTimeout(() => setStatus('idle'), 3000);
      } else {
        setStatus('idle');
      }
    } catch (error) {
      console.error('Newsletter signup error:', error);
      setStatus('idle');
    }
  };

  if (status === 'success') {
    return (
      <section className={`${s.block} ${s.newsletter}`}>
        {sec.title && <h2 className={s.h2}>{sec.title}</h2>}
        {sec.success_text && <p className={s.newsletterSuccess}>{sec.success_text}</p>}
      </section>
    );
  }

  return (
    <section className={`${s.block} ${s.newsletter}`}>
      {sec.title && <h2 className={s.h2}>{sec.title}</h2>}
      {sec.description && <p>{sec.description}</p>}
      <form onSubmit={handleSubmit} className={s.newsletterForm}>
        <input
          type="email"
          placeholder={sec.placeholder || 'Enter your email'}
          value={email}
          onChange={(e) => setEmail(e.target.value)}
          disabled={status === 'loading'}
          required
          aria-label="Email address"
        />
        <button type="submit" className="primary" disabled={status === 'loading'}>
          {status === 'loading' ? 'Signing up...' : sec.button_text || 'Sign up'}
        </button>
      </form>
    </section>
  );
}
