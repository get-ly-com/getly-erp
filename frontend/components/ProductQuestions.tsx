import { FormEvent, useEffect, useState } from 'react';
import c from '@/styles/storeChrome.module.css';

// Questions and answers on a product page (6971). A shopper asks; the shop answers from
// Shop > Reviews > Questions and only answered questions it chose to publish show here.

type Question = { id: string; question: string; answer: string; asker: string; asked_at: string; answered_at: string };
type Call = (name: string, args: Record<string, unknown>) => Promise<any>;

const EMAIL = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;
const SHOWN = 5;
const MIN_QUESTION = 10;
const MAX_QUESTION = 500;
const fmt = (d: string) => new Date(d).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' });
const HONEYPOT = { position: 'absolute', left: '-9999px', width: 1, height: 1, overflow: 'hidden' } as const;

export default function ProductQuestions({ slug, itemId, name, call }: { slug: string; itemId: string; name: string; call: Call }) {
  const [list, setList] = useState<Question[]>([]);
  const [all, setAll] = useState(false);
  const [open, setOpen] = useState(false);

  useEffect(() => {
    let live = true;
    setOpen(false);
    setAll(false);
    call('shop_questions', { p_slug: slug, p_item: itemId })
      .then((rows) => { if (live) setList(Array.isArray(rows) ? rows : []); })
      .catch(() => { if (live) setList([]); });
    return () => { live = false; };
  }, [slug, itemId, call]);

  return (
    <section className={c.reviews} id="questions" aria-labelledby="questions-title">
      <h2 id="questions-title">Questions</h2>
      {list.length === 0 && <p className="muted" style={{ margin: 0 }}>No questions yet. Ask one and the shop will answer it here.</p>}
      {list.length > 0 && (
        <ul className={c.reviewList}>
          {(all ? list : list.slice(0, SHOWN)).map((q) => (
            <li key={q.id}>
              <h3>Q: {q.question}</h3>
              <p className={c.reply}><strong>The shop answered:</strong> {q.answer}</p>
              <p className={c.reviewBy}>{q.asker ? `Asked by ${q.asker}` : 'Asked by a shopper'} on {fmt(q.asked_at)}</p>
            </li>
          ))}
          {list.length > SHOWN && (
            <li className={c.moreRow}><button type="button" onClick={() => setAll(!all)}>{all ? 'Show fewer' : `Show all ${list.length} questions`}</button></li>
          )}
        </ul>
      )}
      {open ? <AskForm slug={slug} itemId={itemId} name={name} call={call} onClose={() => setOpen(false)} />
        : <button type="button" className={c.helpful} onClick={() => setOpen(true)}>Ask a question</button>}
    </section>
  );
}

function AskForm({ slug, itemId, name, call, onClose }: { slug: string; itemId: string; name: string; call: Call; onClose: () => void }) {
  const [question, setQuestion] = useState('');
  const [asker, setAsker] = useState('');
  const [email, setEmail] = useState('');
  const [website, setWebsite] = useState('');
  const [state, setState] = useState<'idle' | 'busy' | 'done'>('idle');
  const [problem, setProblem] = useState('');

  if (state === 'done') {
    return <p role="status" style={{ margin: 0 }}>Thanks. The shop will answer soon{email.trim() ? '' : ', and the answer will show on this page'}.</p>;
  }

  const send = async (event: FormEvent) => {
    event.preventDefault();
    const text = question.trim();
    if (text.length < MIN_QUESTION) { setProblem('Write your question in a few more words'); return; }
    if (email.trim() && !EMAIL.test(email.trim())) { setProblem('Enter a valid email address, or leave it empty'); return; }
    setState('busy');
    setProblem('');
    try {
      await call('shop_ask_question', { p_slug: slug, p_data: { item_id: itemId, question: text, name: asker.trim(), email: email.trim(), website } });
      setState('done');
    } catch (err: any) {
      setProblem(err.message);
      setState('idle');
    }
  };

  return (
    <form onSubmit={send} style={{ display: 'grid', gap: 8, maxWidth: 560, position: 'relative' }}>
      <label>Your question about {name}
        <textarea required rows={3} maxLength={MAX_QUESTION} value={question} onChange={(e) => setQuestion(e.target.value)} style={{ width: '100%' }} />
      </label>
      <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
        <label style={{ flex: '1 1 160px' }}>Your first name (optional)
          <input maxLength={80} autoComplete="given-name" value={asker} onChange={(e) => setAsker(e.target.value)} style={{ width: '100%' }} />
        </label>
        <label style={{ flex: '1 1 200px' }}>Email (optional, only the shop sees it)
          <input type="email" maxLength={254} autoComplete="email" value={email} onChange={(e) => setEmail(e.target.value)} style={{ width: '100%' }} />
        </label>
      </div>
      <label style={HONEYPOT} aria-hidden="true">Website<input tabIndex={-1} autoComplete="off" value={website} onChange={(e) => setWebsite(e.target.value)} /></label>
      {problem && <p className="error small" role="alert" style={{ margin: 0 }}>{problem}</p>}
      <div style={{ display: 'flex', gap: 8 }}>
        <button type="submit" disabled={state === 'busy'}>{state === 'busy' ? 'Sending…' : 'Send question'}</button>
        <button type="button" className="ghost" onClick={onClose}>Cancel</button>
      </div>
    </form>
  );
}
