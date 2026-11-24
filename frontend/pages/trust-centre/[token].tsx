import Head from 'next/head';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import { formatDate } from '@/lib/api';
import { getSupabase } from '@/lib/supabase';

// A company's public trust centre. No account needed: the private link is the key. It only ever shows the items
// and answers the company chose to publish (public.trust_centre, migration 922e). The company manages it on
// Governance > Trust centre and can change the link at any time.

type Item = { section: string; title: string; body: string | null; badge: string | null; valid_until: string | null; link_url: string | null; policy_version: number | null };
type Answer = { category: string; question: string; answer: string };
type Centre = { company: string; intro: string | null; contact_email: string | null; updated_at: string | null; items: Item[]; answers: Answer[] };

const SECTION: Record<string, string> = {
  certification: 'Certifications and audits', security: 'Security practices', privacy: 'Privacy', policy: 'Policies', subprocessor: 'Subprocessors', document: 'Documents'
};
const CATEGORY: Record<string, string> = {
  security: 'Security', privacy: 'Privacy', compliance: 'Compliance', infrastructure: 'Hosting and infrastructure', people: 'People and training', legal: 'Legal', other: 'Other'
};
const ORDER = ['certification', 'security', 'privacy', 'policy', 'subprocessor', 'document'];
const safeLink = (url: string | null) => (url && /^https:\/\/[^\s]+$/.test(url) ? url : null);

export default function PublicTrustCentre() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [centre, setCentre] = useState<Centre | null>(null);
  const [error, setError] = useState('');

  useEffect(() => {
    if (!token) return;
    getSupabase().rpc('trust_centre', { p_token: token }).then(({ data, error: err }) => {
      if (err) setError(err.message || 'This trust centre isn’t available.');
      else setCentre(data as Centre);
    });
  }, [token]);

  const sections = centre ? ORDER.filter((s) => centre.items.some((i) => i.section === s)) : [];
  const categories = centre ? Array.from(new Set(centre.answers.map((a) => a.category))) : [];

  return (
    <div className="auth" style={{ maxWidth: 760 }}>
      <Head><title>{centre ? `${centre.company} trust centre` : 'Trust centre'}</title><meta name="robots" content="noindex" /></Head>
      {!centre && !error && <p className="muted">Loading…</p>}
      {!centre && error && <><h1>Trust centre not available</h1><p className="error">{error}</p></>}
      {centre && (
        <>
          <h1>{centre.company} trust centre</h1>
          {centre.intro && <p style={{ whiteSpace: 'pre-wrap' }}>{centre.intro}</p>}
          <p className="muted small">
            {centre.updated_at ? `Last updated ${formatDate(centre.updated_at)}. ` : ''}
            {centre.contact_email && <>Questions about security? Email <a href={`mailto:${centre.contact_email}`}>{centre.contact_email}</a>.</>}
          </p>

          {sections.map((s) => (
            <section key={s} style={{ margin: '20px 0' }}>
              <h2 style={{ fontSize: '1.15rem', margin: '0 0 8px' }}>{SECTION[s]}</h2>
              <div style={{ display: 'grid', gap: 10 }}>
                {centre.items.filter((i) => i.section === s).map((i, k) => (
                  <div key={k} className="card" style={{ padding: 14 }}>
                    <div style={{ display: 'flex', flexWrap: 'wrap', gap: 8, alignItems: 'baseline', justifyContent: 'space-between' }}>
                      <strong>{i.title}</strong>
                      {i.badge && <span className="chip">{i.badge}</span>}
                    </div>
                    {i.body && <p style={{ whiteSpace: 'pre-wrap', margin: '6px 0 0' }}>{i.body}</p>}
                    <p className="muted small" style={{ margin: '6px 0 0' }}>
                      {[i.policy_version ? `Version ${i.policy_version}` : '', i.valid_until ? `Valid until ${formatDate(i.valid_until)}` : ''].filter(Boolean).join(' · ')}
                      {safeLink(i.link_url) && <>{i.policy_version || i.valid_until ? ' · ' : ''}<a href={safeLink(i.link_url)!} target="_blank" rel="noopener noreferrer nofollow">More detail</a></>}
                    </p>
                  </div>
                ))}
              </div>
            </section>
          ))}

          {centre.answers.length > 0 && (
            <section style={{ margin: '24px 0' }}>
              <h2 style={{ fontSize: '1.15rem', margin: '0 0 8px' }}>Common questions</h2>
              {categories.map((c) => (
                <div key={c} style={{ marginBottom: 12 }}>
                  <h3 style={{ fontSize: '1rem', margin: '8px 0' }}>{CATEGORY[c] || c}</h3>
                  {centre.answers.filter((a) => a.category === c).map((a, k) => (
                    <details key={k} style={{ marginBottom: 6 }}>
                      <summary style={{ cursor: 'pointer' }}>{a.question}</summary>
                      <p style={{ whiteSpace: 'pre-wrap', margin: '6px 0 0 16px' }}>{a.answer}</p>
                    </details>
                  ))}
                </div>
              ))}
            </section>
          )}

          {sections.length === 0 && centre.answers.length === 0 && <p className="muted">Nothing has been published here yet.</p>}
          <p className="muted small" style={{ marginTop: 24 }}>This page shows what {centre.company} has chosen to share. Ask them for anything else you need.</p>
        </>
      )}
    </div>
  );
}
