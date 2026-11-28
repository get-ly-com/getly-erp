import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useRef, useState } from 'react';
import Drawer from '@/components/Drawer';
import HelpArticleFeedback from '@/components/HelpArticleFeedback';
import HelpMarkdown from '@/components/HelpMarkdown';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import { HelpArticle, HelpCard, HelpForPage, helpApi, helpFeedbackApi } from '@/lib/help';
import s from '@/styles/help.module.css';

// Help for using Get-ly itself (migration 892), opened from Help in the app shell. It shows the articles for the page
// you are on first, then search, then every article by category, then how to reach support.
export default function HelpDrawer({ open, onClose, onShortcuts }: { open: boolean; onClose: () => void; onShortcuts: () => void }) {
  const { pathname } = useRouter();
  const [data, setData] = useState<HelpForPage | null>(null);
  const [failed, setFailed] = useState(false);
  const [query, setQuery] = useState('');
  const [results, setResults] = useState<HelpCard[] | null>(null);
  const [article, setArticle] = useState<HelpArticle | null>(null);
  const [opening, setOpening] = useState('');
  const searchBox = useRef<HTMLInputElement>(null);

  // Load the page's articles each time the drawer opens, so it follows the page you are on
  useEffect(() => {
    if (!open) return;
    setArticle(null);
    setFailed(false);
    helpApi.forPage(pathname).then(setData).catch(() => setFailed(true));
    const timer = setTimeout(() => searchBox.current?.focus(), 60);
    return () => clearTimeout(timer);
  }, [open, pathname]);

  useEffect(() => {
    const q = query.trim();
    if (q.length < 2) { setResults(null); return; }
    let live = true;
    const timer = setTimeout(() => {
      helpApi.search(q).then((rows) => { if (live) setResults(rows || []); }).catch(() => { if (live) setResults([]); });
    }, 250);
    return () => { live = false; clearTimeout(timer); };
  }, [query]);

  // A search that still finds nothing after a short pause is logged (no user is stored) so admins know what help to
  // write next (migration 1610). Errors are ignored: before that migration this call simply fails.
  useEffect(() => {
    const q = query.trim();
    if (!results || results.length > 0 || q.length < 3) return;
    const timer = setTimeout(() => { helpFeedbackApi.searchMiss(q).catch(() => undefined); }, 1500);
    return () => clearTimeout(timer);
  }, [results, query]);

  const show = async (slug: string) => {
    setOpening(slug);
    try {
      setArticle(await helpApi.article(slug));
    } catch {
      setFailed(true);
    } finally {
      setOpening('');
    }
  };

  const cards = (rows: HelpCard[]) => (
    <ul className={s.list}>
      {rows.map((row) => (
        <li key={row.slug}>
          <button type="button" className={s.card} onClick={() => show(row.slug)} aria-busy={opening === row.slug}>
            <strong>{row.title}</strong>
            {row.snippet && <span>{row.snippet}</span>}
          </button>
        </li>
      ))}
    </ul>
  );

  const support = data?.support;
  const supportBox = (
    <section className={s.support} aria-labelledby="help-support">
      <strong id="help-support">Contact support</strong>
      {support ? (
        <>
          <p className="muted small">Tell us what you were doing, the page you were on and any message you saw.</p>
          <div className={s.supportActions}>
            <a className="button primary small" href={support.url} target={support.url.startsWith('mailto:') ? undefined : '_blank'} rel="noopener noreferrer">
              <Icon name={support.kind === 'chat' ? 'chat' : 'help'} size={15} /> {support.label}
            </a>
            <a className="button ghost small" href="/status" target="_blank" rel="noopener noreferrer">System status</a>
          </div>
        </>
      ) : (
        <>
          <p className="muted small">Ask the Assistant about your own records, or check the status page if something is not working.</p>
          <div className={s.supportActions}>
            <Link className="button small" href="/dashboard/assistant" onClick={onClose}><Icon name="assistant" size={15} /> Ask the Assistant</Link>
            <a className="button ghost small" href="/status" target="_blank" rel="noopener noreferrer">System status</a>
          </div>
        </>
      )}
    </section>
  );

  return (
    <Drawer open={open} onClose={onClose} width={460}
      title={article ? article.title : 'Help'}
      subtitle={article ? article.category : 'How to use Get-ly'}
      footer={<button type="button" className="ghost small" onClick={() => { onClose(); onShortcuts(); }}><Icon name="keyboard" size={15} /> Keyboard shortcuts</button>}>
      {article ? (
        <div className={s.stack}>
          <button type="button" className={s.back} onClick={() => setArticle(null)}><Icon name="chevron-left" size={15} /> All help</button>
          <HelpMarkdown source={article.body} onNavigate={onClose} />
          <HelpArticleFeedback slug={article.slug} />
          {article.related.length > 0 && (
            <section className={s.section}>
              <h3>Related</h3>
              <ul className={s.linkList}>
                {article.related.map((r) => <li key={r.slug}><button type="button" onClick={() => show(r.slug)}>{r.title}</button></li>)}
              </ul>
            </section>
          )}
          {supportBox}
        </div>
      ) : (
        <div className={s.stack}>
          <div className={s.search}>
            <Icon name="search" size={16} />
            <input ref={searchBox} type="search" value={query} onChange={(e) => setQuery(e.target.value)}
              placeholder="Search help" aria-label="Search help" />
          </div>

          {results ? (
            <section className={s.section} aria-live="polite">
              <h3>{results.length ? `Results for “${query.trim()}”` : 'No results'}</h3>
              {results.length ? cards(results) : <p className="muted small">Try another word, or contact support below.</p>}
            </section>
          ) : failed ? (
            <p className="muted">Help could not be loaded just now. Please try again in a moment.</p>
          ) : !data ? (
            <div className={s.stack} role="status" aria-label="Loading help"><Skeleton height={56} /><Skeleton height={56} /><Skeleton height={56} /></div>
          ) : (
            <>
              {data.page.length > 0 && (
                <section className={s.section}>
                  <h3>For this page</h3>
                  {cards(data.page)}
                </section>
              )}
              <section className={s.section}>
                <h3>All help</h3>
                {data.categories.map((c, n) => (
                  <details key={c.category} className={s.details} open={data.page.length === 0 && n === 0}>
                    <summary>{c.category}</summary>
                    <ul className={s.linkList}>
                      {c.articles.map((a) => <li key={a.slug}><button type="button" onClick={() => show(a.slug)}>{a.title}</button></li>)}
                    </ul>
                  </details>
                ))}
              </section>
            </>
          )}
          {supportBox}
        </div>
      )}
    </Drawer>
  );
}
