import { CSSProperties, useRef, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { FieldPanel, TextPanel } from '@/components/sign/ItemPanel';
import PlacedItem from '@/components/sign/PlacedItem';
import SignPages, { type PageSize, colourOf } from '@/components/sign/SignPages';
import SignPeople from '@/components/sign/SignPeople';
import {
  FIELD_KINDS, type FieldKind, LINE_HEIGHT, MAX_FIELDS, MAX_PAGES, type PageText, type SignField, kindInfo, listMark, newField, pageAt, problems, removeBlank, removePerson
} from '@/lib/signLayout';
import type { Draft } from '@/lib/signDraft';
import d from '@/styles/docs.module.css';
import s from '@/styles/sign.module.css';

const FONT = { sans: 'Helvetica, Arial, sans-serif', serif: '"Times New Roman", Times, serif', mono: '"Courier New", Courier, monospace' };
const whole = (value: string, max: number) => Math.min(max, Math.max(0, Math.floor(Number(value) || 0)));

export default function SignBuilder({ draft, onChange, onSave, onSend, busy, error }: {
  draft: Draft; onChange: (next: Draft) => void; onSave: () => void; onSend: () => void; busy: boolean; error: string;
}) {
  const holder = useRef<HTMLDivElement>(null);
  const [sizes, setSizes] = useState<PageSize[]>([]);
  const [picked, setPicked] = useState<string | null>(null);
  const [placing, setPlacing] = useState<string | null>(null);
  const [notice, setNotice] = useState('');
  const { people, fields, prep } = draft;
  const signers = people.filter((p) => p.role === 'signer');
  const active = signers.find((p) => p.key === placing) || signers[0];
  const pageCount = sizes.length + prep.blanks;
  const todo = problems(people, fields, draft.title);
  const field = fields.find((f) => f.id === picked);
  const text = prep.texts.find((t) => t.id === picked);

  const setFields = (next: SignField[]) => onChange({ ...draft, fields: next });
  const setTexts = (texts: PageText[]) => onChange({ ...draft, prep: { ...prep, texts } });
  const rects = () => [...(holder.current?.querySelectorAll<HTMLElement>('[data-page]') || [])].map((el) => {
    const r = el.getBoundingClientRect();
    return { page: Number(el.dataset.page), left: r.left, top: r.top, width: r.width, height: r.height };
  });
  const locate = (x: number, y: number) => pageAt(rects(), x, y);
  // The spot in the middle of what is on screen, for people who click instead of dragging
  const middle = () => {
    const box = holder.current?.getBoundingClientRect();
    return box ? locate(box.left + box.width / 2, (Math.max(box.top, 0) + Math.min(box.bottom, window.innerHeight)) / 2) : null;
  };

  const place = (kind: string, at: { page: number; x: number; y: number } | null) => {
    if (!at) return;
    const id = crypto.randomUUID();
    if (kind === 'words') {
      const words: PageText = { id, page: at.page, x: Math.min(at.x, 0.55), y: at.y, w: 0.4, text: 'Your text', size: 11, font: 'sans', bold: false, italic: false, underline: false, align: 'left', list: 'none' };
      setTexts([...prep.texts, words]);
    } else {
      if (fields.length >= MAX_FIELDS) { setNotice(`Up to ${MAX_FIELDS} fields fit in one request.`); return; }
      setFields([...fields, newField(kind as FieldKind, at.page, at.x, at.y, active?.key || null, id)]);
    }
    setPicked(id);
  };
  const removePicked = (id: string) => {
    onChange({ ...draft, fields: fields.filter((f) => f.id !== id), prep: { ...prep, texts: prep.texts.filter((t) => t.id !== id) } });
    setPicked(null);
  };
  const nameOf = (key: string | null) => signers.find((p) => p.key === key)?.name.trim() || (key && signers.some((p) => p.key === key) ? 'Signer' : 'Nobody yet');
  // A person changed to "gets a copy" can no longer fill anything in
  const setPeople = (next: Draft['people']) => onChange({
    ...draft, people: next, fields: fields.map((f) => (next.some((p) => p.key === f.signer && p.role === 'signer') ? f : { ...f, signer: null }))
  });

  return (
    <div className={s.build}>
      <div className={s.side}>
        {field && <FieldPanel field={field} signers={signers} onChange={(f) => setFields(fields.map((x) => (x.id === f.id ? f : x)))} onRemove={() => removePicked(field.id)} />}
        {text && <TextPanel key={text.id} text={text} onChange={(t) => setTexts(prep.texts.map((x) => (x.id === t.id ? t : x)))} onRemove={() => removePicked(text.id)} />}

        <section className="card">
          <h2>Add to the page</h2>
          {signers.length > 1 && (
            <label>For
              <select value={active?.key} onChange={(e) => setPlacing(e.target.value)}>{signers.map((p, n) => <option key={p.key} value={p.key}>{p.name.trim() || `Signer ${n + 1}`}</option>)}</select>
            </label>
          )}
          <div className={s.palette}>
            {[...FIELD_KINDS.map((k) => ({ kind: k.kind as string, label: k.label })), { kind: 'words', label: 'Write on page' }].map((k) => (
              <button key={k.kind} type="button" draggable disabled={!sizes.length} onDragStart={(e) => { e.dataTransfer.setData('text/sign-field', k.kind); e.dataTransfer.effectAllowed = 'copy'; }} onClick={() => place(k.kind, middle())}>{k.label}</button>
            ))}
          </div>
          <p className="muted small" style={{ margin: 0 }}>Drag one onto the page, or click to add it in view. Pull its corner to resize.</p>
          <button type="button" disabled={!sizes.length || pageCount >= MAX_PAGES} onClick={() => onChange({ ...draft, prep: { ...prep, blanks: prep.blanks + 1 } })}>Add a blank page</button>
        </section>

        <section className="card">
          <h2>People</h2>
          <SignPeople people={people} ordered={draft.sequential} onChange={setPeople} onRemove={(key) => onChange({ ...draft, ...removePerson(people, fields, key) })} />
          <label className={d.check}><input type="checkbox" checked={draft.sequential} onChange={(e) => onChange({ ...draft, sequential: e.target.checked })} /> Sign one after another, in this order</label>
        </section>

        <section className="card">
          <h2>Message and reminders</h2>
          <label>Title<input maxLength={200} value={draft.title} onChange={(e) => onChange({ ...draft, title: e.target.value })} /></label>
          <label>Message (optional)<textarea rows={3} maxLength={2000} value={draft.message} onChange={(e) => onChange({ ...draft, message: e.target.value })} /></label>
          <div className="form-grid">
            <label>Remind every (days)<input type="number" min={0} max={30} value={draft.remindDays} onChange={(e) => onChange({ ...draft, remindDays: whole(e.target.value, 30) })} /></label>
            <label>Link lasts (days)<input type="number" min={0} max={365} value={draft.expireDays} onChange={(e) => onChange({ ...draft, expireDays: whole(e.target.value, 365) })} /></label>
          </div>
          <p className="muted small" style={{ margin: 0 }}>Use 0 for no reminders, or for a link with no end date.</p>
        </section>

        <section className="card">
          <h2>{todo.length ? 'Before you send' : 'Ready to send'}</h2>
          {todo.length > 0 && <ul className={s.todo}>{todo.map((line) => <li key={line}>{line}</li>)}</ul>}
          <ErrorNotice message={error || notice} />
          <div className={d.inlineActions}>
            <button type="button" className="primary" disabled={busy || todo.length > 0} aria-busy={busy} onClick={onSend}>{busy ? 'Working…' : 'Send'}</button>
            <button type="button" disabled={busy || !draft.title.trim() || people.some((p) => !p.name.trim())} onClick={onSave}>Save draft</button>
          </div>
        </section>
      </div>

      <SignPages bytes={draft.base.bytes} blanks={prep.blanks} holder={holder} onSizes={setSizes} onError={setNotice}
        onDropKind={(kind, x, y) => place(kind, locate(x, y))}
        onRemoveBlank={() => onChange({ ...draft, ...removeBlank(prep, fields, pageCount) })}>
        {(page, size) => (
          <>
            {prep.texts.filter((t) => t.page === page).map((t) => (
              <PlacedItem key={t.id} item={{ ...t, h: 0.02 }} resize="width" selected={picked === t.id} label={`Text: ${t.text.slice(0, 40)}`} className={s.words} locate={locate}
                onSelect={() => setPicked(t.id)} onRemove={() => removePicked(t.id)} onChange={({ h: _h, ...next }) => setTexts(prep.texts.map((x) => (x.id === t.id ? next : x)))}
                style={{
                  // Sizes are in points; the page is drawn at any width, so they follow the page
                  fontSize: `calc(${t.size} * 100cqw / ${size.width})`, lineHeight: LINE_HEIGHT, fontFamily: FONT[t.font], fontWeight: t.bold ? 700 : 400, fontStyle: t.italic ? 'italic' : 'normal',
                  textDecoration: t.underline ? 'underline' : 'none', textAlign: t.align
                }}>
                {t.text.split('\n').map((line, n) => (
                  <div key={n} className={s.wordsRow}>
                    {t.list !== 'none' && <span style={{ width: '1.6em', flex: 'none', textAlign: 'left' }}>{line.trim() ? listMark(t.list, n) : ''}</span>}
                    <span>{line}</span>
                  </div>
                ))}
              </PlacedItem>
            ))}
            {fields.filter((f) => f.page === page).map((f) => (
              <PlacedItem key={f.id} item={f} selected={picked === f.id} label={`${kindInfo(f.kind).label} for ${nameOf(f.signer)}`} className={s.item} locate={locate}
                style={{ '--who': colourOf(signers.findIndex((p) => p.key === f.signer)) } as CSSProperties}
                onSelect={() => setPicked(f.id)} onRemove={() => removePicked(f.id)} onChange={(next) => setFields(fields.map((x) => (x.id === f.id ? next : x)))}>
                <span>{f.kind === 'checkbox' ? '☐' : `${f.label || kindInfo(f.kind).label} · ${nameOf(f.signer)}`}</span>
              </PlacedItem>
            ))}
          </>
        )}
      </SignPages>
    </div>
  );
}
