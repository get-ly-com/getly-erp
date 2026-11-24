import type { GetServerSideProps } from 'next';
import Head from 'next/head';
import Link from 'next/link';
import { BlogTop, PostCard } from '@/components/BlogParts';
import { BLOG_SLUG, BlogCard, BlogHead, POST_SLUG, longDate, plainText, readMinutes, safeHtml, siteOrigin } from '@/lib/blogHtml';
import { serverRpc } from '@/lib/serverRpc';
import b from '@/styles/blog.module.css';

// Public: one blog post at /blog/<company>/<post>. Server rendered with search and share tags.
// marketing.blog_public_post returns live posts only; a draft or a post scheduled for later is a 404.

type Post = BlogCard & { body_html: string; seo_title: string; seo_description: string | null };
type Data = { blog: BlogHead; post: Post; related: BlogCard[] };
type Props = { data: Data; html: string; origin: string };

export const getServerSideProps: GetServerSideProps<Props> = async ({ params, req, res }) => {
  const blog = String(params?.tenant || '').toLowerCase();
  const slug = String(params?.slug || '').toLowerCase();
  if (!BLOG_SLUG.test(blog) || !POST_SLUG.test(slug)) return { notFound: true };
  const result = await serverRpc<Data>('blog_public_post', { p_blog: blog, p_post: slug });
  if (!result.ok) {
    if (result.status === 400) return { notFound: true };
    throw new Error('Blog post did not load');
  }
  res.setHeader('Cache-Control', 'public, s-maxage=60, stale-while-revalidate=300');
  return { props: { data: result.data, html: safeHtml(result.data.post.body_html), origin: siteOrigin(req) } };
};

export default function BlogPost({ data, html, origin }: Props) {
  const { blog, post } = data;
  const url = `${origin}/blog/${blog.slug}/${post.slug}`;
  const description = (post.seo_description || post.excerpt || plainText(html).slice(0, 160)).trim();
  const ld = {
    '@context': 'https://schema.org', '@type': 'BlogPosting', headline: post.title, description,
    datePublished: post.published_at, dateModified: post.updated_at, mainEntityOfPage: url,
    image: post.cover_url ? [post.cover_url] : undefined,
    author: post.author ? { '@type': 'Person', name: post.author } : { '@type': 'Organization', name: blog.company },
    publisher: { '@type': 'Organization', name: blog.company, logo: blog.logo_url ? { '@type': 'ImageObject', url: blog.logo_url } : undefined },
    keywords: post.tags.length ? post.tags.join(', ') : undefined
  };

  return (
    <div className={b.page}>
      <Head>
        <title>{`${post.seo_title} | ${blog.company}`}</title>
        <meta name="description" content={description} />
        <link rel="canonical" href={url} />
        <link rel="alternate" type="application/rss+xml" title={blog.title} href={`${origin}/blog/${blog.slug}/rss.xml`} />
        <meta property="og:type" content="article" />
        <meta property="og:title" content={post.seo_title} />
        <meta property="og:description" content={description} />
        <meta property="og:url" content={url} />
        <meta property="og:site_name" content={blog.company} />
        {post.cover_url && <meta property="og:image" content={post.cover_url} />}
        {post.cover_alt && <meta property="og:image:alt" content={post.cover_alt} />}
        <meta property="article:published_time" content={post.published_at} />
        <meta property="article:modified_time" content={post.updated_at} />
        {post.category && <meta property="article:section" content={post.category} />}
        {post.tags.map((t) => <meta key={t} property="article:tag" content={t} />)}
        <meta name="twitter:card" content={post.cover_url ? 'summary_large_image' : 'summary'} />
        <meta name="twitter:title" content={post.seo_title} />
        <meta name="twitter:description" content={description} />
        {post.cover_url && <meta name="twitter:image" content={post.cover_url} />}
        <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: JSON.stringify(ld).replace(/</g, '\\u003c') }} />
      </Head>
      <BlogTop blog={blog} />
      <article className={b.article}>
        <nav className={b.meta} aria-label="Breadcrumb">
          <Link href={`/blog/${blog.slug}`}>{blog.title}</Link>
          {post.category && <><span aria-hidden="true">/</span><Link href={`/blog/${blog.slug}?category=${encodeURIComponent(post.category)}`}>{post.category}</Link></>}
        </nav>
        <h1>{post.title}</h1>
        {post.excerpt && <p className={b.lede}>{post.excerpt}</p>}
        <div className={b.byline}>
          {post.author && <span>{post.author}</span>}
          <time dateTime={post.published_at}>{longDate(post.published_at)}</time>
          <span>{readMinutes(html)} min read</span>
        </div>
        {post.cover_url && <img className={b.heroImg} src={post.cover_url} alt={post.cover_alt || ''} />}
        <div className={b.body} dangerouslySetInnerHTML={{ __html: html }} />
        {post.tags.length > 0 && (
          <div className={b.tags}>
            {post.tags.map((t) => <Link key={t} className={b.chip} href={`/blog/${blog.slug}?tag=${encodeURIComponent(t)}`}>#{t}</Link>)}
          </div>
        )}
      </article>
      {data.related.length > 0 && (
        <section className={b.related} aria-labelledby="more">
          <h2 id="more">More from {blog.company}</h2>
          <div className={b.grid}>{data.related.map((p) => <PostCard key={p.slug} blog={blog.slug} post={p} />)}</div>
        </section>
      )}
      <footer className={b.foot}><span>© {new Date().getFullYear()} {blog.company}</span><a href={`/blog/${blog.slug}/rss.xml`}>RSS feed</a></footer>
    </div>
  );
}
