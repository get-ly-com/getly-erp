import { ChangeEvent, FormEvent, KeyboardEvent, ReactNode, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';

// Comments and @mentions on an invoice, bill, purchase order or inventory item. Migration 917.
// You see the comments if you can see the record; anyone who can edit the record can comment. Mentioning someone
// rings their bell, and only people who can see the record can be mentioned.
export type CommentRecordType = 'invoice' | 'bill' | 'purchase_order' | 'item';
export const COMMENT_RECORD_TYPES: readonly string[] = ['invoice', 'bill', 'purchase_order', 'item'];

type Person = { id: string; name: string };
type Comment = {
  id: string; body: string; author: string | null; author_id: string | null; mine: boolean;
  created_at: string; edited_at: string | null; mentions: Person[]; can_edit: boolean; can_delete: boolean;
};

const MAX = 4000;

const when = (value: string) => {
  const d = new Date(value);
  if (Number.isNaN(d.getTime())) return '';
  return d.toLocaleString(undefined, { day: 'numeric', month: 'short', year: 'numeric', hour: '2-digit', minute: '2-digit' });
};

// The ids of the picked people whose @Name is still in the text
const mentionedIn = (text: string, picked: Person[]) =>
  Array.from(new Set(picked.filter((p) => text.includes(`@${p.name}`)).map((p) => p.id)));

// Shows @Name in bold for the people the comment mentions
function Body({ text, mentions }: { text: string; mentions: Person[] }) {
  const names = mentions.map((m) => `@${m.name}`).filter((n) => n.length > 1).sort((a, b) => b.length - a.length);
  if (!names.length) return <>{text}</>;
  const parts: ReactNode[] = [];
  let rest = text;
  let key = 0;
  while (rest) {
    let at = -1;
    let hit = '';
    for (const n of names) {
      const i = rest.indexOf(n);
      if (i >= 0 && (at < 0 || i < at)) { at = i; hit = n; }
    }
    if (at < 0) { parts.push(rest); break; }
    if (at > 0) parts.push(rest.slice(0, at));
    parts.push(<strong key={key++}>{hit}</strong>);
    rest = rest.slice(at + hit.length);
  }
  return <>{parts}</>;
}

function Composer({ people, initial = '', initialPeople = [], busy, submitLabel, onSubmit, onCancel }: {
  people: Person[]; initial?: string; initialPeople?: Person[]; busy: boolean; submitLabel: string;
  onSubmit: (body: string, mentions: string[]) => Promise<boolean>; onCancel?: () => void;
}) {
  const [text, setText] = useState(initial);
  const [picked, setPicked] = useState<Person[]>(initialPeople);
  const [query, setQuery] = useState<string | null>(null);
  const [active, setActive] = useState(0);
  const box = useRef<HTMLTextAreaElement>(null);

  const matches = useMemo(() => {
    if (query === null) return [];
    const q = query.toLowerCase();
    return people.filter((p) => p.name.toLowerCase().includes(q)).slice(0, 6);
  }, [people, query]);

  // Is the caret right after "@something" (no spaces yet beyond the first word pair)?
  const findQuery = (value: string, caret: number) => {
    const before = value.slice(0, caret);
    const m = /(^|\s)@([^\s@]{0,30}(?: [^\s@]{0,30})?)$/.exec(before);
    return m ? m[2] : null;
  };

  const change = (e: ChangeEvent<HTMLTextAreaElement>) => {
    setText(e.target.value);
    setQuery(people.length ? findQuery(e.target.value, e.target.selectionStart ?? e.target.value.length) : null);
    setActive(0);
  };

  const pick = (p: Person) => {
    const el = box.current;
    const caret = el?.selectionStart ?? text.length;
    const before = text.slice(0, caret);
    const start = before.lastIndexOf('@');
    if (start < 0) return;
    const next = `${text.slice(0, start)}@${p.name} ${text.slice(caret)}`;
    setText(next);
    setPicked((prev) => (prev.some((x) => x.id === p.id) ? prev : [...prev, p]));
    setQuery(null);
    requestAnimationFrame(() => {
      if (!el) return;
      const pos = start + p.name.length + 2;
      el.focus();
      el.setSelectionRange(pos, pos);
    });
  };

  const keys = (e: KeyboardEvent<HTMLTextAreaElement>) => {
    if (matches.length) {
      if (e.key === 'ArrowDown') { e.preventDefault(); setActive((a) => (a + 1) % matches.length); return; }
      if (e.key === 'ArrowUp') { e.preventDefault(); setActive((a) => (a - 1 + matches.length) % matches.length); return; }
      if (e.key === 'Enter' || e.key === 'Tab') { e.preventDefault(); pick(matches[active]); return; }
      if (e.key === 'Escape') { e.preventDefault(); setQuery(null); return; }
    }
    if (e.key === 'Enter' && (e.ctrlKey || e.metaKey)) { e.preventDefault(); submit(); }
  };

  const submit = async (e?: FormEvent) => {
    e?.preventDefault();
    const body = text.trim();
    if (!body || busy) return;
    const ok = await onSubmit(body, mentionedIn(body, picked));
    if (ok && !onCancel) { setText(''); setPicked([]); setQuery(null); }
  };

  return (
    <form onSubmit={submit} style={{ position: 'relative', marginTop: 8 }}>
      <textarea ref={box} value={text} onChange={change} onKeyDown={keys} rows={3} maxLength={MAX}
        aria-label="Comment" placeholder={people.length ? 'Write a comment. Type @ to mention someone.' : 'Write a comment'}
        style={{ width: '100%', boxSizing: 'border-box', resize: 'vertical' }}
        onBlur={() => setTimeout(() => setQuery(null), 150)} />
      {matches.length > 0 && (
        <ul role="listbox" aria-label="People to mention"
          style={{ position: 'absolute', zIndex: 5, left: 0, right: 0, maxWidth: 320, listStyle: 'none', margin: 0, padding: 4,
            background: 'var(--surface, #fff)', border: '1px solid var(--border, rgba(0,0,0,.12))', borderRadius: 8,
            boxShadow: '0 6px 20px rgba(0,0,0,.12)' }}>
          {matches.map((p, i) => (
            <li key={p.id} role="option" aria-selected={i === active}
              onMouseDown={(ev) => { ev.preventDefault(); pick(p); }}
              style={{ padding: '6px 8px', borderRadius: 6, cursor: 'pointer', background: i === active ? 'var(--hover, rgba(0,0,0,.06))' : 'transparent' }}>
              {p.name}
            </li>
          ))}
        </ul>
      )}
      <div style={{ display: 'flex', gap: 8, alignItems: 'center', justifyContent: 'flex-end', marginTop: 6, flexWrap: 'wrap' }}>
        {text.length > MAX - 200 && <span className="muted small">{MAX - text.length} characters left</span>}
        {onCancel && <button type="button" className="small" disabled={busy} onClick={onCancel}>Cancel</button>}
        <button type="submit" className="small" disabled={busy || !text.trim()}>{busy ? 'Saving...' : submitLabel}</button>
      </div>
    </form>
  );
}

export default function RecordComments({ recordType, recordId, title = 'Comments' }: { recordType: CommentRecordType; recordId: string; title?: string }) {
  const [comments, setComments] = useState<Comment[]>([]);
  const [people, setPeople] = useState<Person[]>([]);
  const [canAdd, setCanAdd] = useState(false);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [editing, setEditing] = useState<string | null>(null);
  const [confirming, setConfirming] = useState<string | null>(null);

  const load = useCallback(async () => {
    if (!recordId) return;
    try {
      const result = await rpc('core', 'comments_list', { p_type: recordType, p_record: recordId });
      setComments(result?.comments || []);
      setPeople(result?.people || []);
      setCanAdd(Boolean(result?.can_add));
      setError('');
    } catch (err: any) {
      setError(err.message || 'Comments could not be loaded.');
    } finally {
      setLoading(false);
    }
  }, [recordType, recordId]);

  useEffect(() => { setLoading(true); setComments([]); setEditing(null); setConfirming(null); load(); }, [load]);

  const told = (notified: number) => (notified === 1 ? 'We let 1 person know.' : notified > 1 ? `We let ${notified} people know.` : undefined);

  const add = async (body: string, mentions: string[]) => {
    setBusy(true);
    try {
      const result = await rpc('core', 'comment_add', { p_type: recordType, p_record: recordId, p_body: body, p_mentions: mentions });
      toast.success('Comment added', { detail: told(Number(result?.notified || 0)) });
      await load();
      return true;
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
      return false;
    } finally {
      setBusy(false);
    }
  };

  const save = async (id: string, body: string, mentions: string[]) => {
    setBusy(true);
    try {
      const result = await rpc('core', 'comment_edit', { p_id: id, p_body: body, p_mentions: mentions });
      toast.success('Comment updated', { detail: told(Number(result?.notified || 0)) });
      setEditing(null);
      await load();
      return true;
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
      return false;
    } finally {
      setBusy(false);
    }
  };

  const remove = async (id: string) => {
    setBusy(true);
    try {
      await rpc('core', 'comment_delete', { p_id: id });
      toast.success('Comment deleted');
      setConfirming(null);
      await load();
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
    } finally {
      setBusy(false);
    }
  };

  if (!recordId) return null;
  return (
    <section id="comments" style={{ marginTop: 16 }} aria-label={title}>
      <h3 style={{ margin: 0 }}>{title}{comments.length ? ` (${comments.length})` : ''}</h3>
      {loading ? <p className="muted small">Loading comments...</p>
        : error ? <p className="muted small">{error}</p>
        : (
          <>
            {!comments.length && <p className="muted small">No comments yet.{canAdd ? ' Leave a note for your team, or type @ to ask someone.' : ''}</p>}
            {comments.length > 0 && (
              <ul style={{ listStyle: 'none', padding: 0, margin: '8px 0 0' }}>
                {comments.map((c) => (
                  <li key={c.id} style={{ padding: '8px 0', borderTop: '1px solid var(--border, rgba(0,0,0,.08))' }}>
                    <div style={{ display: 'flex', gap: 8, alignItems: 'baseline', flexWrap: 'wrap' }}>
                      <strong>{c.author || 'Former team member'}</strong>
                      <span className="muted small">{when(c.created_at)}{c.edited_at ? ' · edited' : ''}</span>
                    </div>
                    {editing === c.id ? (
                      <Composer people={people} initial={c.body} initialPeople={c.mentions} busy={busy} submitLabel="Save"
                        onSubmit={(body, mentions) => save(c.id, body, mentions)} onCancel={() => setEditing(null)} />
                    ) : (
                      <p style={{ margin: '4px 0 0', whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>
                        <Body text={c.body} mentions={c.mentions} />
                      </p>
                    )}
                    {editing !== c.id && (c.can_edit || c.can_delete) && (
                      <div style={{ display: 'flex', gap: 8, marginTop: 4, flexWrap: 'wrap', alignItems: 'center' }}>
                        {confirming === c.id ? (
                          <>
                            <span className="small">Delete this comment? This cannot be undone.</span>
                            <button type="button" className="small" disabled={busy} onClick={() => remove(c.id)}>Delete</button>
                            <button type="button" className="small" disabled={busy} onClick={() => setConfirming(null)}>Keep it</button>
                          </>
                        ) : (
                          <>
                            {c.can_edit && <button type="button" className="small" disabled={busy} onClick={() => { setConfirming(null); setEditing(c.id); }}>Edit</button>}
                            {c.can_delete && <button type="button" className="small" disabled={busy} onClick={() => setConfirming(c.id)}>Delete</button>}
                          </>
                        )}
                      </div>
                    )}
                  </li>
                ))}
              </ul>
            )}
            {canAdd && !editing && <Composer people={people} busy={busy} submitLabel="Add comment" onSubmit={add} />}
          </>
        )}
    </section>
  );
}
