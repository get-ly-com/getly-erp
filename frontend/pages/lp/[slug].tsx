import type { GetServerSideProps } from 'next';
import Head from 'next/head';
import { useEffect, useState } from 'react';
import LandingView, { LandingPage, WebExperience } from '@/components/LandingView';
import { utmFromUrl, visitorId } from '@/lib/marketing';
import { serverRpc } from '@/lib/serverRpc';
import { getSupabase } from '@/lib/supabase';

// Public: a published landing page at /lp/<address>. Rendered on the server so search engines and
// link previews see it. The visit and the form go straight to the database's public functions.

type Props = { slug: string; page: LandingPage | null };

export const getServerSideProps: GetServerSideProps<Props> = async ({ params, res }) => {
  const slug = String(params?.slug || '').toLowerCase();
  if (!/^[a-z0-9][a-z0-9-]{1,58}[a-z0-9]$/.test(slug)) return { notFound: true };
  const result = await serverRpc<LandingPage>('public_page', { p_slug: slug });
  if (!result.ok) {
    if (result.status === 400) return { notFound: true };
    return { props: { slug, page: null } };
  }
  res.setHeader('Cache-Control', 'public, s-maxage=60, stale-while-revalidate=300');
  return { props: { slug, page: result.data } };
};

export default function LandingPagePublic({ slug, page }: Props) {
  const [experience, setExperience] = useState<WebExperience | null>(null);
  useEffect(() => {
    if (!page) return;
    getSupabase().schema('marketing').rpc('web_experience', { p_slug: slug, p_visitor: visitorId(), p_utm: utmFromUrl() })
      .then(({ data }) => { if (data) setExperience(data as WebExperience); }, () => undefined);
    getSupabase().schema('marketing').rpc('page_view', {
      p_slug: slug, p_visitor: visitorId(), p_utm: utmFromUrl(), p_referrer: document.referrer.slice(0, 300)
    }).then(() => undefined, () => undefined);
  }, [slug, page]);

  if (!page) {
    return (
      <div style={{ minHeight: '100vh', display: 'grid', placeItems: 'center', padding: 24, background: 'var(--bg)' }}>
        <div className="card" style={{ maxWidth: 420, textAlign: 'center' }}>
          <h1 style={{ fontSize: 'var(--text-xl)' }}>This page didn’t load</h1>
          <p className="muted">Please refresh in a moment.</p>
        </div>
      </div>
    );
  }

  const submit = async (values: Record<string, string | boolean>) => {
    const { data, error } = await getSupabase().schema('marketing').rpc('page_submit', {
      p_slug: slug, p_visitor: visitorId(), p_data: values, p_utm: utmFromUrl(), p_referrer: document.referrer.slice(0, 300)
    });
    if (error) throw new Error(error.code === 'P0001' ? error.message : 'That didn’t go through. Please try again.');
    return (data as any)?.thanks || page.thanks;
  };

  return (
    <>
      <Head>
        <title>{`${page.title} | ${page.company}`}</title>
        {page.description && <meta name="description" content={page.description} />}
        <meta property="og:title" content={page.title} />
        {page.description && <meta property="og:description" content={page.description} />}
      </Head>
      <LandingView page={page} onSubmit={submit} experience={experience}
        onCta={() => { if (experience) getSupabase().schema('marketing').rpc('web_convert', { p_experience: experience.id, p_visitor: visitorId() }).then(() => undefined, () => undefined); }} />
    </>
  );
}
