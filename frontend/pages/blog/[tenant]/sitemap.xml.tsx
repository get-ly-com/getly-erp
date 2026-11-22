import type { GetServerSideProps } from 'next';
import { BLOG_SLUG, BlogHead, siteOrigin, xml } from '@/lib/blogHtml';
import { serverRpc } from '@/lib/serverRpc';

// Public: XML sitemap of a company's live blog posts at /blog/<company>/sitemap.xml (marketing.blog_sitemap, migration 880).

type SiteMap = { blog: BlogHead; posts: { slug: string; updated_at: string; cover_url: string | null; title: string }[] };

export const getServerSideProps: GetServerSideProps = async ({ params, req, res }) => {
  const blog = String(params?.tenant || '').toLowerCase();
  if (!BLOG_SLUG.test(blog)) return { notFound: true };
  const result = await serverRpc<SiteMap>('blog_sitemap', { p_blog: blog });
  if (!result.ok) {
    if (result.status === 400) return { notFound: true };
    res.statusCode = 503;
    res.end();
    return { props: {} };
  }
  const home = `${siteOrigin(req)}/blog/${result.data.blog.slug}`;
  const urls = [
    `  <url><loc>${xml(home)}</loc>${result.data.posts[0] ? `<lastmod>${new Date(result.data.posts[0].updated_at).toISOString()}</lastmod>` : ''}<changefreq>daily</changefreq></url>`,
    ...result.data.posts.map((p) => `  <url><loc>${xml(`${home}/${p.slug}`)}</loc><lastmod>${new Date(p.updated_at).toISOString()}</lastmod>`
      + (p.cover_url ? `<image:image><image:loc>${xml(p.cover_url)}</image:loc><image:title>${xml(p.title)}</image:title></image:image>` : '') + '</url>')
  ].join('\n');
  res.setHeader('Content-Type', 'application/xml; charset=utf-8');
  res.setHeader('Cache-Control', 'public, s-maxage=600, stale-while-revalidate=1200');
  res.end(`<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" xmlns:image="http://www.google.com/schemas/sitemap-image/1.1">
${urls}
</urlset>`);
  return { props: {} };
};

export default function Sitemap() {
  return null;
}
