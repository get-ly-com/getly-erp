import { FormEvent, useMemo, useState } from 'react';
import Modal from '@/components/Modal';
import { pluralize } from '@/lib/industry';
import { replaceWord } from '@/lib/words/replace';
import { areaName, keyOf, withDrafts, type Catalogue, type Change, type EditorData } from './data';

const LIST = 300;
// The server takes this many at a time
const MOST = 3000;

type Shared = {
  data: EditorData;
  catalogue: Catalogue;
  area: string;
  busy: boolean;
  onClose: () => void;
  save: (changes: Change[], done: string) => void;
};

/** "Call customers patients": finds every phrase with the word and saves the ticked ones as drafts */
export function ReplaceDialog({ data, catalogue, area, from: start, busy, onClose, save }: Shared & { from: string }) {
  const [from, setFrom] = useState(start);
  const [to, setTo] = useState('');
  const [fromMany, setFromMany] = useState<string | null>(null);
  const [toMany, setToMany] = useState<string | null>(null);
  const [off, setOff] = useState<Set<string>>(new Set());
  const [open, setOpen] = useState(false);
  const [shown, setShown] = useState(LIST);
  const pair = {
    from: from.trim(),
    to: to.trim(),
    fromMany: fromMany ?? (from.trim() && pluralize(from.trim())),
    toMany: toMany ?? (to.trim() && pluralize(to.trim())),
  };

  const found = useMemo(() => {
    if (!open || !pair.from || !pair.to) return [];
    const mine = new Map(
      withDrafts(data.live.words, data.drafts).map(([where, source, text]) => [keyOf(where, source), text]),
    );
    return catalogue.phrases
      .filter((p) => !area || !p.areas.length || p.areas.includes(area))
      .flatMap(({ text }) => {
        // A phrase already reworded keeps that wording, with only this word changed
        const words = replaceWord(mine.get(keyOf(area, text)) ?? mine.get(keyOf('', text)) ?? text, pair);
        return words ? [{ text, words }] : [];
      });
  }, [open, data, catalogue, area, pair.from, pair.to, pair.fromMany, pair.toMany]);
  const chosen = found.filter(({ text }) => !off.has(text));
  const flip = (text: string) =>
    setOff((now) => {
      const next = new Set(now);
      if (!next.delete(text)) next.add(text);
      return next;
    });
  const edited =
    <T,>(set: (value: T) => void) =>
    (value: T) => {
      set(value);
      setOpen(false);
      setOff(new Set());
      setShown(LIST);
    };

  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (!open) return setOpen(true);
    save(
      chosen.map(({ text, words }) => ({ area, source: text, words })),
      `${chosen.length.toLocaleString()} drafts saved`,
    );
  };

  return (
    <Modal title="Change a word in every phrase" onClose={onClose} wide>
      <form className="stack" onSubmit={submit}>
        <p className="muted">
          {area ? `Only in ${areaName(area)}.` : 'Everywhere in the app.'} You see the list first, and nothing changes
          for your team until you publish.
        </p>
        <div className="form-grid">
          <label>
            ErpJoy says
            <input
              required
              autoFocus
              value={from}
              maxLength={60}
              placeholder="Customer"
              onChange={(e) => edited(setFrom)(e.target.value)}
            />
          </label>
          <label>
            You say
            <input
              required
              value={to}
              maxLength={60}
              placeholder="Patient"
              onChange={(e) => edited(setTo)(e.target.value)}
            />
          </label>
          <label>
            More than one, ErpJoy says
            <input value={pair.fromMany} maxLength={60} onChange={(e) => edited(setFromMany)(e.target.value)} />
          </label>
          <label>
            More than one, you say
            <input value={pair.toMany} maxLength={60} onChange={(e) => edited(setToMany)(e.target.value)} />
          </label>
        </div>
        {open && !found.length && <p className="notice">No phrase uses that word.</p>}
        {open && found.length > 0 && (
          <>
            <p role="status">
              {found.length.toLocaleString()} phrases use it. Untick any that should stay as they are.
              {chosen.length > MOST &&
                ` Up to ${MOST.toLocaleString()} can be saved at a time, so choose one module first.`}
            </p>
            <div className="table-wrap" style={{ maxHeight: '40vh', overflow: 'auto' }}>
              <table>
                <thead>
                  <tr>
                    <th>
                      <span className="sr-only">Change it</span>
                    </th>
                    <th>Now</th>
                    <th>After</th>
                  </tr>
                </thead>
                <tbody>
                  {found.slice(0, shown).map(({ text, words }) => (
                    <tr key={text}>
                      <td>
                        <input
                          type="checkbox"
                          aria-label={`Change ${text}`}
                          checked={!off.has(text)}
                          onChange={() => flip(text)}
                        />
                      </td>
                      <td className="wrap">{text}</td>
                      <td className="wrap">{words}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            {found.length > shown && (
              <p className="muted">
                The first {shown.toLocaleString()} are shown. The other {(found.length - shown).toLocaleString()} are
                changed too.{' '}
                <button type="button" className="link" onClick={() => setShown(found.length)}>
                  Show them all
                </button>
              </p>
            )}
          </>
        )}
        <div className="form-actions">
          <button type="button" onClick={onClose}>
            Cancel
          </button>
          {!open || !found.length ? (
            <button className="primary">Show the phrases</button>
          ) : (
            <button className="primary" disabled={busy || !chosen.length || chosen.length > MOST}>
              Save {chosen.length.toLocaleString()} as drafts
            </button>
          )}
        </div>
      </form>
    </Modal>
  );
}

/** For wording that isn't in the list */
export function AddDialog({ catalogue, area, text: start, busy, onClose, save }: Shared & { text: string }) {
  const [source, setSource] = useState(start);
  const [words, setWords] = useState('');
  const missing = source.trim() !== '' && !catalogue.phrases.some((p) => p.text === source.trim());
  return (
    <Modal title="Add a phrase" onClose={onClose}>
      <form
        className="stack"
        onSubmit={(e) => {
          e.preventDefault();
          save([{ area, source: source.trim(), words: words.trim() }], 'Draft saved');
        }}
      >
        <p className="muted">
          Type the wording exactly as ErpJoy shows it, capitals included.{' '}
          {area ? `It changes only in ${areaName(area)}.` : 'It changes everywhere.'}
        </p>
        <label>
          ErpJoy’s wording
          <input required autoFocus maxLength={300} value={source} onChange={(e) => setSource(e.target.value)} />
        </label>
        <label>
          Your wording
          <input required maxLength={500} value={words} onChange={(e) => setWords(e.target.value)} />
        </label>
        {missing && (
          <p className="notice">
            ErpJoy doesn’t show this exact wording today. You can still save it: it starts working if a later update
            adds it.
          </p>
        )}
        <div className="form-actions">
          <button type="button" onClick={onClose}>
            Cancel
          </button>
          <button className="primary" disabled={busy}>
            Save draft
          </button>
        </div>
      </form>
    </Modal>
  );
}
