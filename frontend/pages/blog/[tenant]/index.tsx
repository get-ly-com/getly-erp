import type { GetServerSideProps } from 'next';
import Head from 'next/head';
import Link from 'next/link';
import { BlogTop, PostCard } from '@/components/BlogParts';
import { BLOG_SLUG, BlogCard, BlogHead, siteOrigin } from '@/lib/blogHtml';
import { serverRpc } from '@/lib/serverRpc';
import b from '@/styles/blog.module.css';

// Public: a company's blog at /blog/<address>. Rendered on the server so search engines and link
// previews see it. marketing.blog_public returns live posts only (migration 880).

type Data = {
  blog: BlogHead; posts: BlogCard[]; total: number; page: number; page_size: number;
  tag: string | null; category: string | null; categories: { name: string; count: number }[];
};
type Props = { data: Data | null; origin: string };

export const getServerSideProps: GetServerSideProps<Props> = async ({ params, query, req, res }) => {
  const blog = String(params?.tenant || '').toLowerCase();
  if (!BLOG_SLUG.test(blog)) return { notFound: true };
  const tag = typeof query.tag === 'string' ? query.tag.slice(0, 40) : '';
  const category = typeof query.category === 'string' ? query.category.slice(0, 60) : '';
  const page = Math.max(1, Math.min(500, parseInt(String(query.page || '1'), 10) || 1));
  const result = await serverRpc<Data>('blog_public', { p_blog: blog, p_filters: { tag, category, page } });
  if (!result.ok) {
    if (result.status === 400) return { notFound: true };
    return { props: { data: null, origin: siteOrigin(req) } };
  }
  res.setHeader('Cache-Control', 'public, s-maxage=60, stale-while-revalidate=300');
  return { props: { data: result.data, origin: siteOrigin(req) } };
};

const href = (slug: string, q: { tag?: string | null; category?: string | null; page?: number }) => {
  const sp = new URLSearchParams();
  if (q.tag) sp.set('tag', q.tag);
  if (q.category) sp.set('category', q.category);
  if (q.page && q.page > 1) sp.set('page', String(q.page));
  const s = sp.toString();
  return `/blog/${slug}${s ? `?${s}` : ''}`;
};

export default function BlogIndex({ data, origin }: Props) {
  if (!data) {
    return (
      <div className={b.page}><div className={b.empty}><h1>This blog didn’t load</h1><p>Please refresh in a moment.</p></div></div>
    );
  }
  const { blog } = data;
  const pages = Math.max(1, Math.ceil(data.total / data.page_size));
  const canonical = `${origin}${href(blog.slug, { category: data.category, tag: data.tag, page: data.page })}`;
  const description = blog.intro || `News and articles from ${blog.company}.`;
  const heading = data.tag ? `Posts tagged “${data.tag}”` : data.category || blog.title;

  return (
    <div className={b.page}>
      <Head>
        <title>{data.tag || data.category ? `${heading} | ${blog.title}` : blog.title}</title>
        <meta name="description" content={description} />
        <link rel="canonical" href={canonical} />
        <link rel="alternate" type="application/rss+xml" title={blog.title} href={`${origin}/blog/${blog.slug}/rss.xml`} />
        <meta property="og:type" content="website" />
        <meta property="og:title" content={blog.title} />
        <meta property="og:description" content={description} />
        <meta property="og:url" content={canonical} />
        <meta property="og:site_name" content={blog.company} />
        {data.posts[0]?.cover_url && <meta property="og:image" content={data.posts[0].cover_url} />}
        <meta name="twitter:card" content={data.posts[0]?.cover_url ? 'summary_large_image' : 'summary'} />
        {(data.tag || data.page > 1) && <meta name="robots" content="noindex, follow" />}
      </Head>
      <BlogTop blog={blog} />
      <section className={b.hero}>
        <h1>{heading}</h1>
        {!data.tag && !data.category && blog.intro && <p>{blog.intro}</p>}
      </section>
      {data.categories.length > 0 && (
        <nav className={b.filters} aria-label="Categories">
          <Link href={href(blog.slug, {})} className={`${b.chip} ${!data.category && !data.tag ? b.chipOn : ''}`}>All posts</Link>
          {data.categories.map((c) => (
            <Link key={c.name} href={href(blog.slug, { category: c.name })} className={`${b.chip} ${data.category === c.name ? b.chipOn : ''}`}
              aria-current={data.category === c.name ? 'page' : undefined}>{c.name} <span aria-hidden="true">{c.count}</span></Link>
          ))}
          {data.tag && <span className={`${b.chip} ${b.chipOn}`}>#{data.tag}</span>}
        </nav>
      )}
      {data.posts.length === 0 ? (
        <div className={b.empty}><p>{data.total === 0 && !data.tag && !data.category ? 'No posts yet. Check back soon.' : 'No posts match.'}</p></div>
      ) : (
        <div className={b.grid}>{data.posts.map((p) => <PostCard key={p.slug} blog={blog.slug} post={p} />)}</div>
      )}
      {pages > 1 && (
        <nav className={b.pager} aria-label="Pages">
          {data.page > 1 ? <Link className="button ghost" href={href(blog.slug, { ...data, page: data.page - 1 })} rel="prev">Newer posts</Link> : <span />}
          {data.page < pages ? <Link className="button ghost" href={href(blog.slug, { ...data, page: data.page + 1 })} rel="next">Older posts</Link> : <span />}
        </nav>
      )}
      <footer className={b.foot}><span>© {new Date().getFullYear()} {blog.company}</span><a href={`/blog/${blog.slug}/sitemap.xml`}>Sitemap</a></footer>
    </div>
  );
}
