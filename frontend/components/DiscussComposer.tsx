import { ClipboardEvent, DragEvent, KeyboardEvent, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';
import { Avatar } from '@/components/ProjectForms';
import { toast } from '@/components/Toast';
import { Glyph, Person } from '@/components/DiscussParts';
import { FileRef, PendingFiles, useUploads } from '@/components/DiscussFiles';
import s from '@/styles/discuss.module.css';

// The message box: text with @mentions, plus files by button, paste or drag and drop.
// Used for the conversation and for a thread's replies.

const isWide = () => typeof window !== 'undefined' && window.matchMedia('(min-width: 721px)').matches;

// Drafts survive moving between conversations and threads
const drafts = new Map<string, string>();

export default function Composer({ draftKey, channelId, placeholder, people, allowChannel, onSend, onSchedule, onEditLast, autoFocus = true }: {
  draftKey: string; channelId: string; placeholder: string; people: Person[]; allowChannel: boolean;
  onSend: (text: string, files: FileRef[]) => void; onEditLast?: () => void; autoFocus?: boolean;
  // Send later. Resolves true once it's scheduled, so the box only clears then.
  onSchedule?: (text: string, files: FileRef[], at: string) => Promise<boolean>;
}) {
  const [text, setText] = useState(() => drafts.get(draftKey) || '');
  const [mention, setMention] = useState<{ query: string; start: number } | null>(null);
  const [pick, setPick] = useState(0);
  const [dragging, setDragging] = useState(false);
  const box = useRef<HTMLTextAreaElement>(null);
  const picker = useRef<HTMLInputElement>(null);
  const files = useUploads(channelId);

  useEffect(() => {
    if (autoFocus && isWide()) box.current?.focus();
  }, [draftKey]);

  // Grow with the text, up to about eight lines
  useLayoutEffect(() => {
    const el = box.current;
    if (!el) return;
    el.style.height = 'auto';
    el.style.height = `${Math.min(el.scrollHeight, 200)}px`;
  }, [text]);

  const options = useMemo(() => {
    if (!mention) return [];
    const q = mention.query.toLowerCase();
    const list: { id: string; label: string; note?: string }[] = people
      .filter((p) => p.name.toLowerCase().startsWith(q) || p.name.toLowerCase().includes(` ${q}`) || p.email.toLowerCase().startsWith(q))
      .slice(0, 6).map((p) => ({ id: p.user_id, label: p.name, note: p.email }));
    if (allowChannel && 'channel'.startsWith(q)) list.push({ id: 'channel', label: 'channel', note: 'Tell everyone here' });
    return list;
  }, [mention, people, allowChannel]);

  const update = (value: string, caret: number) => {
    setText(value);
    drafts.set(draftKey, value);
    const before = value.slice(0, caret);
    const found = /(^|\s)@([^\s@]{0,30}(?: [^\s@]{0,20})?)$/.exec(before);
    if (found) {
      setMention({ query: found[2], start: caret - found[2].length - 1 });
      setPick(0);
    } else setMention(null);
  };

  const choose = (label: string) => {
    if (!mention) return;
    const el = box.current;
    const caret = el?.selectionStart ?? text.length;
    const next = `${text.slice(0, mention.start)}@${label} ${text.slice(caret)}`;
    setText(next);
    drafts.set(draftKey, next);
    setMention(null);
    const pos = mention.start + label.length + 2;
    requestAnimationFrame(() => { el?.focus(); el?.setSelectionRange(pos, pos); });
  };

  const canSend = (!!text.trim() || files.ready.length > 0) && !files.busy;

  const submit = () => {
    if (files.busy) { toast.info('Still uploading', { detail: 'Send once the files are ready.' }); return; }
    if (!canSend) return;
    onSend(text, files.ready);
    setText('');
    drafts.delete(draftKey);
    files.clear();
    setMention(null);
  };

  const schedule = async (at: string) => {
    if (files.busy) { toast.info('Still uploading', { detail: 'Schedule it once the files are ready.' }); return; }
    if (!canSend || !onSchedule) return;
    if (await onSchedule(text, files.ready, at)) {
      setText('');
      drafts.delete(draftKey);
      files.clear();
      setMention(null);
    }
  };

  const onKeyDown = (e: KeyboardEvent<HTMLTextAreaElement>) => {
    if (mention && options.length) {
      if (e.key === 'ArrowDown') { e.preventDefault(); setPick((p) => (p + 1) % options.length); return; }
      if (e.key === 'ArrowUp') { e.preventDefault(); setPick((p) => (p - 1 + options.length) % options.length); return; }
      if (e.key === 'Enter' || e.key === 'Tab') { e.preventDefault(); choose(options[pick].label); return; }
      if (e.key === 'Escape') { e.preventDefault(); setMention(null); return; }
    }
    if (e.key === 'Enter' && !e.shiftKey && !e.nativeEvent.isComposing) {
      e.preventDefault();
      submit();
      return;
    }
    if (e.key === 'ArrowUp' && !text && onEditLast) {
      e.preventDefault();
      onEditLast();
    }
  };

  const onPaste = (e: ClipboardEvent<HTMLTextAreaElement>) => {
    const pasted = Array.from(e.clipboardData?.files || []);
    if (pasted.length) { e.preventDefault(); files.add(pasted); }
  };
  const hasFiles = (e: DragEvent) => Array.from(e.dataTransfer?.types || []).includes('Files');
  const onDrop = (e: DragEvent<HTMLFormElement>) => {
    if (!hasFiles(e)) return;
    e.preventDefault();
    setDragging(false);
    files.add(e.dataTransfer.files);
  };

  const listId = `mentions-${draftKey}`;
  return (
    <form className={`${s.composer} ${dragging ? s.composerDrop : ''}`} onSubmit={(e) => { e.preventDefault(); submit(); }}
      onDragOver={(e) => { if (hasFiles(e)) { e.preventDefault(); setDragging(true); } }}
      onDragLeave={(e) => { if (!e.currentTarget.contains(e.relatedTarget as Node)) setDragging(false); }}
      onDrop={onDrop}>
      {mention && options.length > 0 && (
        <ul className={s.mentionList} role="listbox" id={listId} aria-label="People to mention">
          {options.map((o, i) => (
            <li key={o.id} role="option" aria-selected={i === pick} id={`${listId}-${i}`}
              className={i === pick ? s.mentionActive : ''} onMouseDown={(e) => { e.preventDefault(); choose(o.label); }}>
              {o.id === 'channel' ? <span className={s.atIcon} aria-hidden="true">@</span> : <Avatar name={o.label} size={22} />}
              <strong>{o.label}</strong>{o.note && <span className="muted">{o.note}</span>}
            </li>
          ))}
        </ul>
      )}
      <PendingFiles uploads={files.uploads} onRemove={files.remove} />
      <div className={s.composerBox}>
        <input ref={picker} type="file" multiple hidden onChange={(e) => { if (e.target.files) files.add(e.target.files); e.target.value = ''; }} />
        <button type="button" className={s.attach} aria-label="Attach files" title="Attach files" onClick={() => picker.current?.click()}><Glyph name="clip" size={17} /></button>
        <textarea ref={box} rows={1} value={text} placeholder={placeholder} aria-label={placeholder} maxLength={8000}
          role="combobox" aria-expanded={!!(mention && options.length)} aria-controls={listId} aria-autocomplete="list"
          aria-activedescendant={mention && options.length ? `${listId}-${pick}` : undefined}
          onChange={(e) => update(e.target.value, e.target.selectionStart)} onKeyDown={onKeyDown} onPaste={onPaste}
          onBlur={() => setTimeout(() => setMention(null), 120)} />
        {onSchedule && <ScheduleButton disabled={!canSend} onPick={schedule} />}
        <button type="submit" className={`primary always ${s.send}`} aria-label="Send message" disabled={!canSend}><Glyph name="send" size={16} /></button>
      </div>
      <div className={s.hint} aria-hidden="true">
        {dragging ? 'Drop files to attach them' : <><span className="kbd">Enter</span> to send · <span className="kbd">Shift</span>+<span className="kbd">Enter</span> for a new line · <span className="kbd">@</span> to mention · paste or drop files</>}
      </div>
    </form>
  );
}

// "Send later" menu beside the send button
const atNine = (days: number) => { const d = new Date(); d.setDate(d.getDate() + days); d.setHours(9, 0, 0, 0); return d.toISOString(); };
const nextMonday = () => { const d = new Date(); return atNine(((8 - d.getDay()) % 7) || 7); };
const LATER = [
  { label: 'In 1 hour', at: () => new Date(Date.now() + 3600_000).toISOString() },
  { label: 'Tomorrow at 9:00', at: () => atNine(1) },
  { label: 'Next Monday at 9:00', at: nextMonday }
];
const localInput = (d: Date) => new Date(d.getTime() - d.getTimezoneOffset() * 60_000).toISOString().slice(0, 16);

function ScheduleButton({ disabled, onPick }: { disabled: boolean; onPick: (at: string) => void }) {
  const [open, setOpen] = useState(false);
  const [custom, setCustom] = useState('');
  const box = useRef<HTMLSpanElement>(null);
  useEffect(() => {
    if (!open) return;
    const close = (e: MouseEvent) => { if (!box.current?.contains(e.target as Node)) setOpen(false); };
    const esc = (e: globalThis.KeyboardEvent) => { if (e.key === 'Escape') setOpen(false); };
    document.addEventListener('click', close);
    document.addEventListener('keydown', esc);
    return () => { document.removeEventListener('click', close); document.removeEventListener('keydown', esc); };
  }, [open]);
  const pick = (at: string) => { setOpen(false); onPick(at); };
  const min = localInput(new Date(Date.now() + 2 * 60_000));
  return (
    <span className={s.remindBox} ref={box}>
      <button type="button" className={s.attach} aria-label="Schedule message" title="Send later" aria-expanded={open}
        disabled={disabled} onClick={() => { setCustom(''); setOpen(!open); }}>
        <Glyph name="clock" size={17} />
      </button>
      {open && (
        <span className={`${s.remindMenu} ${s.menuUp}`} role="menu">
          <strong>Send later</strong>
          {LATER.map((o) => <button key={o.label} type="button" role="menuitem" onClick={() => pick(o.at())}>{o.label}</button>)}
          <span className={s.customTime}>
            <input type="datetime-local" aria-label="Pick a date and time" min={min} value={custom} onChange={(e) => setCustom(e.target.value)} />
            <button type="button" className="small" disabled={!custom} onClick={() => pick(new Date(custom).toISOString())}>Schedule</button>
          </span>
        </span>
      )}
    </span>
  );
}
