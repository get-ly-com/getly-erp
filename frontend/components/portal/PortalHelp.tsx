import { FormEvent, useCallback, useEffect, useRef, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { dayText } from '@/lib/marketing';
import p from '@/styles/portal.module.css';

// The customer's side of help articles, questions and feedback (migration 9320). Staff run them from Customer portal.

type Get = <T>(what: string, params?: Record<string, string>) => Promise<T>;
type Post = (body: Record<string, unknown>) => Promise<any>;
type Props = { company: string; get: Get; post: Post; onError: (err: any) => void };

type Heading = { id: string; title: string; topic: string };
type Article = Heading & { body: string; my_vote: boolean | null };
type Answer = { id: string; body: string; best: boolean; created_at: string };
type Mine = {
  id: string;
  question: string;
  created_at: string;
  status: 'open' | 'answered' | 'hidden';
  shared: boolean;
  answers: Answer[];
};
type Shared = { id: string; question: string; answers: Answer[] };
type Sent = {
  id: string;
  rating: number;
  area: string;
  comment: string | null;
  reply: string | null;
  created_at: string;
};

const STARS = ['Very poor', 'Poor', 'OK', 'Good', 'Very good'];
const starText = (n: number) => `${n} ${n === 1 ? 'star' : 'stars'}`;

export function byTopic(list: Heading[]): [string, Heading[]][] {
  const topics = new Map<string, Heading[]>();
  for (const a of list) topics.set(a.topic, [...(topics.get(a.topic) || []), a]);
  return [...topics];
}

function Failed({ what, onRetry }: { what: string; onRetry: () => void }) {
  return (
    <p className="error">
      {what} didn’t load.{' '}
      <button type="button" className="small" onClick={onRetry}>
        Try again
      </button>
    </p>
  );
}

export function HelpArticles({ company, get, post, onError }: Props) {
  const [all, setAll] = useState<Heading[] | null>(null);
  const [found, setFound] = useState<{ words: string; list: Heading[] } | null>(null);
  const [words, setWords] = useState('');
  const [article, setArticle] = useState<Article | null>(null);
  const [busy, setBusy] = useState(false);
  const [failed, setFailed] = useState(false);

  const load = useCallback(() => {
    setFailed(false);
    get<Heading[]>('help').then(setAll, () => setFailed(true));
  }, [get]);
  useEffect(() => {
    load();
  }, [load]);

  // Opening or closing an article replaces the button that was pressed, so move focus to the new heading
  const heading = useRef<HTMLHeadingElement>(null);
  const shown = useRef<string | undefined>(undefined);
  useEffect(() => {
    if (shown.current !== article?.id) heading.current?.focus();
    shown.current = article?.id;
  }, [article?.id]);

  const attempt = async (work: () => Promise<void>) => {
    setBusy(true);
    try {
      await work();
    } catch (err: any) {
      onError(err);
    } finally {
      setBusy(false);
    }
  };
  const search = (e: FormEvent) => {
    e.preventDefault();
    const q = words.trim();
    if (!q) {
      setFound(null);
      return;
    }
    attempt(async () => setFound({ words: q, list: await get<Heading[]>('help', { q }) }));
  };
  const open = (id: string) => attempt(async () => setArticle(await get<Article>('help_article', { id })));
  const vote = async (helpful: boolean) => {
    if (!article) return;
    setBusy(true);
    try {
      await post({ action: 'help_vote', id: article.id, helpful });
      setArticle({ ...article, my_vote: helpful });
    } catch (err: any) {
      toast.error('Your answer wasn’t saved', { detail: err.message });
    } finally {
      setBusy(false);
    }
  };

  if (failed)
    return (
      <section className="card">
        <Failed what="Help articles" onRetry={load} />
      </section>
    );
  if (!all)
    return (
      <section className="card">
        <Skeleton height={60} />
      </section>
    );
  if (all.length === 0) return null; // nothing written yet: customers just see the request form

  if (article) {
    return (
      <article className="card stack">
        <div>
          <button type="button" className="small" onClick={() => setArticle(null)}>
            Back to all articles
          </button>
        </div>
        <div>
          <h2 ref={heading} tabIndex={-1} className={p.articleTitle}>
            {article.title}
          </h2>
          <span className="muted small">{article.topic}</span>
        </div>
        <div className={p.words}>{article.body}</div>
        <div className={p.vote}>
          <span>Did this help?</span>
          <button
            type="button"
            className="small"
            aria-pressed={article.my_vote === true}
            disabled={busy}
            onClick={() => vote(true)}
          >
            Yes
          </button>
          <button
            type="button"
            className="small"
            aria-pressed={article.my_vote === false}
            disabled={busy}
            onClick={() => vote(false)}
          >
            No
          </button>
          <span className="muted small" role="status">
            {article.my_vote === true
              ? 'Thank you.'
              : article.my_vote === false
                ? `Sorry about that. Send ${company} a request below.`
                : ''}
          </span>
        </div>
      </article>
    );
  }

  const list = found ? found.list : all;
  return (
    <section className="card stack">
      <h3 ref={heading} tabIndex={-1} className={p.focusHeading} style={{ margin: 0 }}>
        Help articles
      </h3>
      <form className={p.search} onSubmit={search} role="search">
        <input
          type="search"
          aria-label="Search the help articles"
          placeholder="e.g. returns"
          maxLength={100}
          value={words}
          onChange={(e) => {
            setWords(e.target.value);
            if (!e.target.value) setFound(null);
          }}
        />
        <button disabled={busy}>Search</button>
      </form>
      {found && (
        <p className="muted small" role="status" style={{ margin: 0 }}>
          {list.length === 0
            ? `Nothing found for “${found.words}”. Try other words, or send ${company} a request below.`
            : `${list.length} ${list.length === 1 ? 'article' : 'articles'} for “${found.words}”`}
        </p>
      )}
      {byTopic(list).map(([topic, items]) => (
        <div key={topic}>
          <h4 className={p.topic}>{topic}</h4>
          <ul className={p.articles}>
            {items.map((a) => (
              <li key={a.id}>
                <button type="button" className={p.asLink} disabled={busy} onClick={() => open(a.id)}>
                  {a.title}
                </button>
              </li>
            ))}
          </ul>
        </div>
      ))}
    </section>
  );
}

function Answers({ list, company }: { list: Answer[]; company: string }) {
  return (
    <>
      {list.map((a) => (
        <div key={a.id} className={p.answer}>
          <div className={p.words}>{a.body}</div>
          <span className="muted small">
            {company} · {dayText(a.created_at)}
          </span>
        </div>
      ))}
    </>
  );
}

export function Questions({ company, get, post, onError, help }: Props & { help: boolean }) {
  const [data, setData] = useState<{ mine: Mine[]; shared: Shared[] } | null>(null);
  const [failed, setFailed] = useState(false);
  const [text, setText] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  const load = useCallback(() => {
    setFailed(false);
    return get<{ mine: Mine[]; shared: Shared[] }>('questions').then(setData, (err) => {
      setFailed(true);
      onError(err);
    });
  }, [get]); // eslint-disable-line react-hooks/exhaustive-deps -- onError is a new function on every render
  useEffect(() => {
    load();
  }, [load]);

  const ask = async (e: FormEvent) => {
    e.preventDefault();
    setBusy(true);
    setError('');
    try {
      await post({ action: 'question', question: text });
      toast.success('Question sent', { detail: `We’ll email you when ${company} answers.` });
      setText('');
      load();
    } catch (err: any) {
      setError(err.message);
    } finally {
      setBusy(false);
    }
  };

  return (
    <>
      <section className="card">
        <h3 style={{ marginTop: 0 }}>Ask a question</h3>
        <form onSubmit={ask} className={p.fields}>
          <label>
            Your question
            <textarea
              required
              rows={3}
              minLength={5}
              maxLength={2000}
              value={text}
              onChange={(e) => setText(e.target.value)}
            />
          </label>
          <p className="muted small" style={{ margin: 0 }}>
            {company} may show your question and its answer to other customers, never your name.{' '}
            {help ? 'For anything private, use Help instead.' : 'Leave out anything private.'}
          </p>
          {error && (
            <p className="error" role="alert">
              {error}
            </p>
          )}
          <div className="form-actions">
            <button className="primary" disabled={busy}>
              Send question
            </button>
          </div>
        </form>
      </section>
      {failed ? (
        <section className="card">
          <Failed what="Questions" onRetry={load} />
        </section>
      ) : !data ? (
        <section className="card">
          <Skeleton height={80} />
        </section>
      ) : (
        <>
          <section className="card">
            <h3 style={{ marginTop: 0 }}>Your questions</h3>
            {data.mine.length === 0 ? (
              <p className="muted" style={{ margin: 0 }}>
                None yet.
              </p>
            ) : (
              data.mine.map((q) => (
                <div key={q.id} className={p.item}>
                  <strong className={p.words}>{q.question}</strong>
                  <span className="muted small">
                    Asked {dayText(q.created_at)} ·{' '}
                    {q.status === 'hidden'
                      ? 'Closed'
                      : q.status === 'open'
                        ? 'Waiting for an answer'
                        : q.shared
                          ? 'Answered, shown to all customers'
                          : 'Answered, only you can see this'}
                  </span>
                  <Answers list={q.answers} company={company} />
                </div>
              ))
            )}
          </section>
          {data.shared.length > 0 && (
            <section className="card">
              <h3 style={{ marginTop: 0 }}>Questions other customers asked</h3>
              {data.shared.map((q) => (
                <details key={q.id} className={p.item}>
                  <summary className={p.words}>{q.question}</summary>
                  <Answers list={q.answers} company={company} />
                </details>
              ))}
            </section>
          )}
        </>
      )}
    </>
  );
}

export function Feedback({ company, get, post, onError }: Props) {
  const [data, setData] = useState<{ areas: string[]; mine: Sent[] } | null>(null);
  const [failed, setFailed] = useState(false);
  const [form, setForm] = useState({ rating: 0, area: '', comment: '' });
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  const load = useCallback(() => {
    setFailed(false);
    return get<{ areas: string[]; mine: Sent[] }>('feedback').then(setData, (err) => {
      setFailed(true);
      onError(err);
    });
  }, [get]); // eslint-disable-line react-hooks/exhaustive-deps -- onError is a new function on every render
  useEffect(() => {
    load();
  }, [load]);

  if (failed)
    return (
      <section className="card">
        <Failed what="Feedback" onRetry={load} />
      </section>
    );
  if (!data)
    return (
      <section className="card">
        <Skeleton height={160} />
      </section>
    );

  const send = async (e: FormEvent) => {
    e.preventDefault();
    if (!form.rating) {
      setError('Choose from 1 to 5 stars');
      return;
    }
    setBusy(true);
    setError('');
    try {
      await post({ action: 'feedback', rating: form.rating, area: form.area || data.areas[0], comment: form.comment });
      toast.success('Thank you for your feedback', { detail: `It has gone to ${company}.` });
      setForm({ rating: 0, area: '', comment: '' });
      load();
    } catch (err: any) {
      setError(err.message);
    } finally {
      setBusy(false);
    }
  };

  return (
    <>
      <section className="card">
        <h3 style={{ marginTop: 0 }}>How are we doing?</h3>
        <form onSubmit={send} className={p.fields}>
          <fieldset className={p.stars}>
            <legend>Your rating</legend>
            {STARS.map((label, i) => (
              <label key={label} className={i < form.rating ? p.starOn : ''} title={label}>
                <input
                  type="radio"
                  name="rating"
                  className="sr-only"
                  checked={form.rating === i + 1}
                  onChange={() => {
                    setForm({ ...form, rating: i + 1 });
                    setError('');
                  }}
                />
                <span aria-hidden="true">★</span>
                <span className="sr-only">
                  {starText(i + 1)}, {label}
                </span>
              </label>
            ))}
            <span className="muted small" aria-hidden="true">
              {form.rating ? STARS[form.rating - 1] : ''}
            </span>
          </fieldset>
          <label>
            What is it about?
            <select value={form.area || data.areas[0]} onChange={(e) => setForm({ ...form, area: e.target.value })}>
              {data.areas.map((a) => (
                <option key={a}>{a}</option>
              ))}
            </select>
          </label>
          <label>
            Comment (optional)
            <textarea
              rows={4}
              maxLength={2000}
              value={form.comment}
              onChange={(e) => setForm({ ...form, comment: e.target.value })}
            />
          </label>
          <p className="muted small" style={{ margin: 0 }}>
            Only {company} sees this, with your name.
          </p>
          {error && (
            <p className="error" role="alert">
              {error}
            </p>
          )}
          <div className="form-actions">
            <button className="primary" disabled={busy}>
              Send feedback
            </button>
          </div>
        </form>
      </section>
      <section className="card">
        <h3 style={{ marginTop: 0 }}>Feedback you’ve sent</h3>
        {data.mine.length === 0 ? (
          <EmptyState compact icon="inbox" title="None yet" />
        ) : (
          data.mine.map((f) => (
            <div key={f.id} className={p.item}>
              <strong>
                {starText(f.rating)}, {f.area}
              </strong>
              {f.comment && <span className={p.words}>{f.comment}</span>}
              <span className="muted small">Sent {dayText(f.created_at)}</span>
              {f.reply && (
                <div className={p.answer}>
                  <div className={p.words}>{f.reply}</div>
                  <span className="muted small">{company}</span>
                </div>
              )}
            </div>
          ))
        )}
      </section>
    </>
  );
}
