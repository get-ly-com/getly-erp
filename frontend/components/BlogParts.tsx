import Link from 'next/link';
import { BlogCard, BlogHead, longDate } from '@/lib/blogHtml';
import b from '@/styles/blog.module.css';

// Shared parts of the public blog pages (/blog/<company>).

export function BlogTop({ blog }: { blog: BlogHead }) {
  return (
    <header className={b.top}>
      <Link href={`/blog/${blog.slug}`} className={b.brand}>
        {blog.logo_url ? <img src={blog.logo_url} alt="" /> : <span className={b.mark} aria-hidden="true">{blog.company.trim().charAt(0).toUpperCase()}</span>}
        <strong>{blog.company}</strong>
      </Link>
      <a className={b.rss} href={`/blog/${blog.slug}/rss.xml`}>RSS feed</a>
    </header>
  );
}

export function PostCard({ blog, post }: { blog: string; post: BlogCard }) {
  return (
    <Link href={`/blog/${blog}/${post.slug}`} className={b.card}>
      {post.cover_url ? <img className={b.cover} src={post.cover_url} alt={post.cover_alt || ''} loading="lazy" /> : <div className={b.coverBlank} aria-hidden="true" />}
      <div className={b.cardBody}>
        {post.category && <span className={b.cat}>{post.category}</span>}
        <h2>{post.title}</h2>
        {post.excerpt && <p>{post.excerpt}</p>}
        <div className={b.meta}><time dateTime={post.published_at}>{longDate(post.published_at)}</time>{post.author && <span>· {post.author}</span>}</div>
      </div>
    </Link>
  );
}
