import Link from 'next/link';
import { FormEvent, KeyboardEvent, useEffect, useRef, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import BrainAsk from '@/components/BrainAsk';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import { toast } from '@/components/Toast';
import { api, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { store } from '@/lib/ui';
import s from '@/styles/assistant.module.css';

type Action = { id: string; kind: string; title: string; detail: string; link: string; link_label: string; priority: number };
type Feed = { actions: Action[]; note?: string; unavailable?: string[] };

const MAX_QUESTION = 500;
const HISTORY_TURNS = 6;
const EXPLAIN_MONTH = 'Explain my month so far in plain words: how sales, money in and out, and profit compare with last month, what stands out, and the two or three things I should do next.';
const SUGGESTIONS = ['Did we sell more than last month?', 'Who owes us the most?', 'What did we spend the most on?'];

const KIND_LABELS: Record<string, string> = {
  overdue_invoice: 'Money owed',
  bank_match: 'Banking',
  stock: 'Stock',
  chat: 'Chat',
  leave: 'Leave',
  pay_run: 'Payroll',
  quiet_deal: 'Deals'
};
const KIND_ICONS: Record<string, string> = { overdue_invoice: 'invoice', bank_match: 'bank', stock: 'inventory', chat: 'chat', leave: 'leave', pay_run: 'money', quiet_deal: 'deal' };

// The same "done for today" list as the Today page, so ticking in one place ticks both
const doneKey = (tenant: string, day: string) => `getly:todo-done:${tenant}:${day}`;

export default function Assistant() {
  return <AppShell><AssistantPage /></AppShell>;
}

function AssistantPage() {
  const account = useAccount();
  const tenant = account?.tenantId || '';
  const day = today();
  const [feed, setFeed] = useState<Feed | null>(null);
  const [feedError, setFeedError] = useState('');
  const [loading, setLoading] = useState(true);
  const [done, setDone] = useState<string[]>([]);
  const [checking, setChecking] = useState<string[]>([]);

  const load = async () => {
    setLoading(true);
    try {
      setFeed(await api.get('/api/analytics/assistant/actions'));
      setFeedError('');
    } catch (err: any) {
      setFeedError(err.message);
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    load();
  }, []);

  useEffect(() => {
    if (tenant) setDone(store.get<string[]>(doneKey(tenant, day), []));
  }, [tenant]);

  const save = (list: string[]) => {
    setDone(list);
    store.set(doneKey(tenant, day), list);
  };

  const check = (action: Action) => {
    setChecking((list) => [...list, action.id]);
    setTimeout(() => {
      setChecking((list) => list.filter((id) => id !== action.id));
      save([...store.get<string[]>(doneKey(tenant, day), []), action.id]);
      toast.success('Done for today', {
        detail: 'It comes back tomorrow if it still needs you.',
        action: { label: 'Undo', onClick: () => save(store.get<string[]>(doneKey(tenant, day), []).filter((id) => id !== action.id)) }
      });
    }, 520);
  };

  const allOpen = (feed?.actions || []).filter((action) => !done.includes(action.id));
  const [kind, setKind] = useState('all');
  const kinds = Array.from(new Set(allOpen.map((action) => action.kind)));
  const filter = kinds.includes(kind) ? kind : 'all';
  const open = filter === 'all' ? allOpen : allOpen.filter((action) => action.kind === filter);
  const countOf = (k: string) => allOpen.filter((action) => action.kind === k).length;
  const urgent = allOpen.filter((action) => action.kind === 'overdue_invoice' || action.kind === 'pay_run').length;

  return (
    <div className={`stack ${s.layout}`}>
      <div className="page-head">
        <div>
          <h1>Assistant</h1>
          <p className="muted">Ask about your numbers, and see what needs you across your apps.</p>
          <p className={s.needs} aria-live="polite">
            {!feed ? (loading ? 'Checking what needs you…' : '') : allOpen.length
              ? <><a href="#todo-title">{allOpen.length} {allOpen.length === 1 ? 'thing needs' : 'things need'} you</a>{urgent ? `, ${urgent} about money or pay` : ''}.</>
              : 'Nothing needs you right now.'}
          </p>
        </div>
        <button type="button" className={`always ${s.touch}`} onClick={load} disabled={loading} aria-busy={loading}>{loading ? 'Checking…' : 'Check again'}</button>
      </div>

      <BrainAsk />

      <p className="muted small" style={{ margin: 0 }}>
        Agents prepare reminders, purchase orders, the month-end checklist and spare-cash moves for you to approve. <Link href="/dashboard/brain/agents">See agents</Link>
      </p>

      <Ask />

      <section className="card todo" aria-labelledby="todo-title">
        <div className="section-head">
          <div>
            <h2 id="todo-title">To do</h2>
            <p className="muted">Things across your apps that need you, most urgent first.</p>
          </div>
          {feed && allOpen.length > 0 && <span className="count-pill" aria-label={`${allOpen.length} open`}>{allOpen.length}</span>}
        </div>
        {feed && kinds.length > 1 && (
          <div className={s.filterRow}>
            <Segmented size="sm" label="Show to-dos for" value={filter} onChange={setKind}
              options={[{ value: 'all', label: `All (${allOpen.length})` }, ...kinds.slice(0, 4).map((k) => ({ value: k, label: `${KIND_LABELS[k] || 'Other'} (${countOf(k)})` }))]} />
          </div>
        )}
        <ErrorNotice message={feedError} onRetry={load} />
        {!feed && loading && (
          <div className="todo-list" aria-busy="true">
            {[0, 1, 2].map((n) => (
              <div className="todo-row" key={n}>
                <Skeleton width={22} height={22} radius={999} />
                <div style={{ flex: 1, display: 'grid', gap: 6 }}><Skeleton width="55%" height={13} /><Skeleton width="80%" height={11} /></div>
              </div>
            ))}
          </div>
        )}
        {feed?.note && <p className="muted">{feed.note}</p>}
        {feed && !feed.note && allOpen.length === 0 && (
          <EmptyState tone="done" icon="inbox" compact title="You're all caught up"
            line="Nothing needs you right now. Time is yours again." secondary={{ label: 'Go to Today', href: '/dashboard/today' }} />
        )}
        {feed && open.length > 0 && (
          <ul className="todo-list">
            {open.map((action) => {
              const ticking = checking.includes(action.id);
              return (
                <li key={action.id} className={`todo-row ${ticking ? 'is-checking' : ''}`}>
                  <button type="button" className={`todo-check always ${s.touch}`} aria-label={`Mark "${action.title}" as done for today`} onClick={() => check(action)} disabled={ticking || !tenant}>
                    <svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="12" cy="12" r="10" /><path d="M7.5 12.5l3 3 6-6.5" /></svg>
                  </button>
                  <span className="todo-icon" aria-hidden="true"><Icon name={KIND_ICONS[action.kind] || 'sparkle'} size={16} /></span>
                  <Link href={action.link} className="todo-text">
                    <strong>{action.title}</strong>
                    <span>{action.detail}</span>
                  </Link>
                  <span className="todo-meta">
                    <span className="chip">{KIND_LABELS[action.kind] || 'To do'}</span>
                    <Link href={action.link} className="button ghost small todo-go">{action.link_label}<Icon name="arrow-right" size={14} /></Link>
                  </span>
                </li>
              );
            })}
          </ul>
        )}
        {feed?.unavailable && feed.unavailable.length > 0 && (
          <p className="muted small">We couldn&apos;t check {feed.unavailable.join(', ')} just now.</p>
        )}
      </section>
    </div>
  );
}

type Turn = { question: string; text: string };
type ThreadSummary = { id: string; title: string; created_at: string; updated_at: string; turns: number };
type ThreadFull = { id: string; title: string; turns: { question: string; answer: string }[] };

const when = (iso: string) => {
  const d = new Date(iso);
  return d.toDateString() === new Date().toDateString()
    ? d.toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' })
    : d.toLocaleDateString(undefined, { day: 'numeric', month: 'short' });
};

function Ask() {
  const [question, setQuestion] = useState('');
  const [turns, setTurns] = useState<Turn[]>([]);
  const [pending, setPending] = useState('');
  const [error, setError] = useState('');
  const [failed, setFailed] = useState<{ text: string; shown: string } | null>(null);
  const { busy, run } = useSubmit();
  const end = useRef<HTMLDivElement>(null);
  const [threadId, setThreadId] = useState<string | null>(null);
  const [threads, setThreads] = useState<ThreadSummary[] | null>(null);
  const [historyError, setHistoryError] = useState('');
  const [opening, setOpening] = useState('');
  const [confirming, setConfirming] = useState('');
  const [renaming, setRenaming] = useState<{ id: string; title: string } | null>(null);

  const loadThreads = async () => {
    try {
      setThreads(await rpc<ThreadSummary[]>('core', 'assistant_list_threads'));
      setHistoryError('');
    } catch (err: any) {
      setHistoryError(err.message);
      setThreads((list) => list || []);
    }
  };

  useEffect(() => {
    loadThreads();
  }, []);

  const openThread = async (id: string) => {
    if (busy || id === threadId) return;
    setOpening(id);
    try {
      const thread = await rpc<ThreadFull>('core', 'assistant_get_thread', { p_thread: id });
      setTurns(thread.turns.map((turn) => ({ question: turn.question, text: turn.answer })));
      setThreadId(thread.id);
      setError('');
    } catch (err: any) {
      toast.error('We could not open that conversation', { detail: err.message });
    } finally {
      setOpening('');
    }
  };

  const startNew = () => {
    setThreadId(null);
    setTurns([]);
    setQuestion('');
    setError('');
  };

  const remove = async (id: string) => {
    try {
      await rpc('core', 'assistant_delete_thread', { p_thread: id });
      setThreads((list) => (list || []).filter((t) => t.id !== id));
      if (id === threadId) startNew();
      toast.success('Conversation deleted');
    } catch (err: any) {
      toast.error('We could not delete that conversation', { detail: err.message });
    } finally {
      setConfirming('');
    }
  };

  const rename = async (event: FormEvent) => {
    event.preventDefault();
    if (!renaming) return;
    const title = renaming.title.trim();
    if (!title) return;
    try {
      await rpc('core', 'assistant_rename_thread', { p_thread: renaming.id, p_title: title });
      setThreads((list) => (list || []).map((t) => (t.id === renaming.id ? { ...t, title } : t)));
      setRenaming(null);
    } catch (err: any) {
      toast.error('We could not rename that conversation', { detail: err.message });
    }
  };

  const ask = (text: string, shown = text) => run(async () => {
    setError('');
    setFailed(null);
    setPending(shown);
    try {
      // The last few turns of this conversation, so follow-ups like "and last month?" make sense
      const history = turns.slice(-HISTORY_TURNS).map((turn) => ({ question: turn.question.slice(0, MAX_QUESTION), answer: turn.text.slice(0, 1500) }));
      const result = await api.post('/api/analytics/assistant/ask', history.length ? { question: text, history } : { question: text });
      setTurns((list) => [...list, { question: shown, text: result.answer }]);
      if (text === question.trim()) setQuestion('');
      try {
        const id = await rpc<string>('core', 'assistant_save_turn', { p_question: shown, p_answer: String(result.answer ?? ''), p_thread: threadId });
        setThreadId(id);
        loadThreads();
      } catch (err: any) {
        toast.error('We could not save this answer', { detail: err.message });
      }
    } catch (err: any) {
      setError(err.message);
      setFailed({ text, shown });
    } finally {
      setPending('');
    }
  });

  useEffect(() => {
    end.current?.scrollIntoView({ block: 'nearest', behavior: 'smooth' });
  }, [turns.length, pending]);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    const text = question.trim();
    if (!text) return setError('Type a question first');
    ask(text);
  };

  // Enter sends, Shift+Enter makes a new line
  const onKey = (event: KeyboardEvent<HTMLTextAreaElement>) => {
    if (event.key === 'Enter' && !event.shiftKey && !event.nativeEvent.isComposing) {
      event.preventDefault();
      event.currentTarget.form?.requestSubmit();
    }
  };

  return (
    <section className={`card ${s.ask}`} aria-labelledby="ask-title">
      <div className={s.askHead}>
        <span className={s.spark} aria-hidden="true"><Icon name="assistant" size={18} /></span>
        <div>
          <h2 id="ask-title">Explain my month</h2>
          <p className="muted">A written summary of this month against last month, from your own numbers. Needs the AI assistant switched on.</p>
        </div>
      </div>

      {(turns.length > 0 || pending) && (
        <div className={s.thread} aria-live="polite">
          {turns.map((turn, n) => (
            <div key={n} style={{ display: 'contents' }}>
              <div className={s.question}>{turn.question}</div>
              <div className={s.answerRow}>
                <span className={s.avatar} aria-hidden="true"><Icon name="assistant" size={14} /></span>
                <div className={s.answer}>
                  {turn.text}
                  <small>Written by AI from your numbers. Check anything important before acting on it.</small>
                </div>
              </div>
            </div>
          ))}
          {pending && (
            <>
              <div className={s.question}>{pending}</div>
              <div className={s.answerRow} role="status" aria-label="Thinking">
                <span className={s.avatar} aria-hidden="true"><Icon name="assistant" size={14} /></span>
                <div className={`${s.answer} ${s.thinking}`}>
                  <span className={s.dots} aria-hidden="true"><i /><i /><i /></span>
                  <Skeleton width="92%" height={11} /><Skeleton width="76%" height={11} /><Skeleton width="54%" height={11} />
                </div>
              </div>
            </>
          )}
          <div ref={end} />
        </div>
      )}

      {turns.length === 0 && !pending && (
        <div className={s.suggestions}>
          <button type="button" className={`${s.suggestion} always`} disabled={busy} onClick={() => ask(EXPLAIN_MONTH, 'Explain my month')}>
            <Icon name="sparkle" size={14} />Explain my month
          </button>
          {SUGGESTIONS.map((text) => (
            <button key={text} type="button" className={`${s.suggestion} always`} disabled={busy} onClick={() => ask(text)}>{text}</button>
          ))}
        </div>
      )}

      <form onSubmit={submit} className={s.composer}>
        <label className="sr-only" htmlFor="ask-box">Your question about this month</label>
        <textarea
          id="ask-box"
          rows={2}
          maxLength={MAX_QUESTION}
          value={question}
          onChange={(e) => setQuestion(e.target.value)}
          onKeyDown={onKey}
          placeholder="Ask anything, like: did we sell more than last month?"
        />
        <div className={s.composerFoot}>
          <span className={s.count}>{question.length}/{MAX_QUESTION}</span>
          <span className="row-actions">
            {turns.length > 0 && (
              <button type="button" className="ghost small always" disabled={busy} onClick={() => ask(EXPLAIN_MONTH, 'Explain my month')}>Explain my month</button>
            )}
            <button className={`small always ${s.touch}`} disabled={busy} aria-busy={busy}>{busy ? 'Thinking…' : 'Ask'}<Icon name="arrow-right" size={14} /></button>
          </span>
        </div>
      </form>
      {error && <div style={{ margin: '0 var(--s-5) var(--s-5)' }}><ErrorNotice message={error} onRetry={failed ? () => ask(failed.text, failed.shown) : undefined} /></div>}

      <div className={s.history}>
        <div className={s.historyHead}>
          <div>
            <h3 id="history-title">Recent conversations</h3>
            <p className="muted small">Saved for you only. Nobody else in your company can see them.</p>
          </div>
          <button type="button" className="ghost small always" disabled={busy || (!threadId && turns.length === 0)} onClick={startNew}>
            <Icon name="plus" size={14} />New conversation
          </button>
        </div>
        {historyError && <ErrorNotice message="We couldn’t load your saved conversations just now." onRetry={loadThreads} />}
        {threads === null && (
          <div className={s.historyList} aria-busy="true">
            {[0, 1, 2].map((n) => <Skeleton key={n} width={`${70 - n * 12}%`} height={13} />)}
          </div>
        )}
        {threads && threads.length === 0 && !historyError && (
          <p className="muted small" style={{ margin: 0 }}>Your questions and answers are saved here, so you can come back to them later.</p>
        )}
        {threads && threads.length > 0 && (
          <ul className={s.historyList} aria-labelledby="history-title">
            {threads.map((thread) => {
              const active = thread.id === threadId;
              if (confirming === thread.id) {
                return (
                  <li key={thread.id} className={`${s.historyRow} ${s.confirm}`}>
                    <span>Delete &ldquo;{thread.title}&rdquo;? This can&apos;t be undone.</span>
                    <span className="row-actions">
                      <button type="button" className={`danger small always ${s.touch}`} autoFocus onClick={() => remove(thread.id)}>Delete</button>
                      <button type="button" className={`ghost small always ${s.touch}`} onClick={() => setConfirming('')}>Keep it</button>
                    </span>
                  </li>
                );
              }
              if (renaming?.id === thread.id) {
                return (
                  <li key={thread.id} className={s.historyRow}>
                    <form onSubmit={rename} className={s.renameForm}>
                      <label className="sr-only" htmlFor={`rename-${thread.id}`}>Conversation name</label>
                      <input id={`rename-${thread.id}`} autoFocus maxLength={120} value={renaming.title}
                        onChange={(e) => setRenaming({ id: thread.id, title: e.target.value })}
                        onKeyDown={(e) => { if (e.key === 'Escape') setRenaming(null); }} />
                      <button className="primary small always" disabled={!renaming.title.trim()}>Save</button>
                      <button type="button" className="ghost small always" onClick={() => setRenaming(null)}>Cancel</button>
                    </form>
                  </li>
                );
              }
              return (
                <li key={thread.id} className={`${s.historyRow} ${active ? s.active : ''}`}>
                  <button type="button" className={`${s.historyOpen} always`} disabled={busy || !!opening}
                    aria-current={active ? 'true' : undefined} onClick={() => openThread(thread.id)}>
                    <strong>{thread.title}</strong>
                    <span>{opening === thread.id ? 'Opening…' : `${thread.turns} ${thread.turns === 1 ? 'question' : 'questions'} · ${when(thread.updated_at)}`}</span>
                  </button>
                  <span className={s.historyTools}>
                    <button type="button" className={`ghost small always ${s.touch}`} aria-label={`Rename "${thread.title}"`} onClick={() => setRenaming({ id: thread.id, title: thread.title })}>Rename</button>
                    <button type="button" className={`ghost small always ${s.touch}`} aria-label={`Delete "${thread.title}"`} onClick={() => setConfirming(thread.id)}>Delete</button>
                  </span>
                </li>
              );
            })}
          </ul>
        )}
      </div>
    </section>
  );
}
