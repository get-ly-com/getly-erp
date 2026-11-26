import type { GetServerSideProps } from 'next';
import { BLOG_SLUG, BlogCard, BlogHead, safeHtml, siteOrigin, xml } from '@/lib/blogHtml';
import { serverRpc } from '@/lib/serverRpc';

// Public: RSS 2.0 feed of the latest 30 live posts at /blog/<company>/rss.xml (marketing.blog_feed, migration 880).

type Feed = { blog: BlogHead; posts: (BlogCard & { body_html: string })[] };

export const getServerSideProps: GetServerSideProps = async ({ params, req, res }) => {
  const blog = String(params?.tenant || '').toLowerCase();
  if (!BLOG_SLUG.test(blog)) return { notFound: true };
  const result = await serverRpc<Feed>('blog_feed', { p_blog: blog });
  if (!result.ok) {
    if (result.status === 400) return { notFound: true };
    res.statusCode = 503;
    res.end();
    return { props: {} };
  }
  const origin = siteOrigin(req);
  const home = `${origin}/blog/${result.data.blog.slug}`;
  const items = result.data.posts.map((p) => {
    const link = `${home}/${p.slug}`;
    return `    <item>
      <title>${xml(p.title)}</title>
      <link>${xml(link)}</link>
      <guid isPermaLink="true">${xml(link)}</guid>
      <pubDate>${new Date(p.published_at).toUTCString()}</pubDate>
      ${p.author ? `<dc:creator>${xml(p.author)}</dc:creator>` : ''}
      ${p.category ? `<category>${xml(p.category)}</category>` : ''}
      ${p.excerpt ? `<description>${xml(p.excerpt)}</description>` : ''}
      <content:encoded><![CDATA[${safeHtml(p.body_html).replace(/]]>/g, ']]]]><![CDATA[>')}]]></content:encoded>
    </item>`;
  }).join('\n');
  const body = `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:atom="http://www.w3.org/2005/Atom" xmlns:content="http://purl.org/rss/1.0/modules/content/" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>${xml(result.data.blog.title)}</title>
    <link>${xml(home)}</link>
    <description>${xml(result.data.blog.intro || `News and articles from ${result.data.blog.company}.`)}</description>
    <atom:link href="${xml(`${home}/rss.xml`)}" rel="self" type="application/rss+xml" />
    <lastBuildDate>${new Date(result.data.posts[0]?.published_at || Date.now()).toUTCString()}</lastBuildDate>
${items}
  </channel>
</rss>`;
  res.setHeader('Content-Type', 'application/rss+xml; charset=utf-8');
  res.setHeader('Cache-Control', 'public, s-maxage=300, stale-while-revalidate=600');
  res.end(body);
  return { props: {} };
};

export default function Rss() {
  return null;
}
