import { FormEvent, useDeferredValue, useEffect, useMemo, useState } from 'react';
import { areaName, keyOf, withDrafts, type Catalogue, type Change, type EditorData } from './data';

const PAGE = 50;

type Row = { text: string; areas: string[]; known: boolean };
type Props = {
  data: EditorData;
  catalogue: Catalogue;
  area: string;
  setArea: (area: string) => void;
  busy: boolean;
  save: (changes: Change[], done: string) => void;
  openReplace: (from: string) => void;
  openAdd: (text: string) => void;
};

/** Search every phrase and change it in place */
export default function WordList({ data, catalogue, area, setArea, busy, save, openReplace, openAdd }: Props) {
  const [search, setSearch] = useState('');
  const [shown, setShown] = useState(PAGE);
  const wanted = useDeferredValue(search.trim().toLowerCase());
  useEffect(() => setShown(PAGE), [wanted, area]);

  const words = useMemo(
    () =>
      new Map(withDrafts(data.live.words, data.drafts).map(([where, source, text]) => [keyOf(where, source), text])),
    [data],
  );
  const drafts = useMemo(() => new Set(data.drafts.map((d) => keyOf(d.area, d.source))), [data]);

  const rows = useMemo(() => {
    const known = new Set(catalogue.phrases.map((p) => p.text));
    // Phrases somebody added by hand, or that ErpJoy has since reworded, stay in the list so they can be changed back
    const extra: Row[] = [...new Set([...data.live.words.map((x) => x[1]), ...data.drafts.map((d) => d.source)])]
      .filter((text) => !known.has(text))
      .map((text) => ({ text, areas: [], known: false }));
    const all: Row[] = [...extra, ...catalogue.phrases.map((p) => ({ ...p, known: true }))].filter(
      (row) => !area || !row.areas.length || row.areas.includes(area),
    );
    if (!wanted) {
      // Nothing searched for: your own changes, then menus and buttons used all over, then the rest. Parts of sentences last.
      const place = (row: Row) =>
        words.has(keyOf(area, row.text)) ? 0 : !/^\p{Lu}/u.test(row.text) ? 3 : row.areas.length ? 2 : 1;
      return all
        .map((row) => ({ row, at: place(row) }))
        .sort((a, b) => a.at - b.at)
        .map(({ row }) => row);
    }
    const rank = (row: Row) => {
      const text = row.text.toLowerCase();
      if (text === wanted) return 0;
      if (text.startsWith(wanted)) return 1;
      if (text.includes(wanted)) return 2;
      const mine = words.get(keyOf(area, row.text)) || words.get(keyOf('', row.text));
      return mine?.toLowerCase().includes(wanted) ? 1 : 9;
    };
    return all
      .map((row) => ({ row, at: rank(row) }))
      .filter(({ at }) => at < 9)
      .sort((a, b) => a.at - b.at || a.row.text.length - b.row.text.length)
      .map(({ row }) => row);
  }, [catalogue, data, area, wanted, words]);

  return (
    <section className="stack" aria-label="Phrases">
      <div className="report-filters">
        <label>
          Search
          <input
            type="search"
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            placeholder="Customer, Save, Invoice total"
          />
        </label>
        <label>
          Change it in
          <select value={area} onChange={(e) => setArea(e.target.value)}>
            <option value="">Everywhere</option>
            {catalogue.areas
              .map((a) => [a, areaName(a)])
              .sort(([, a], [, b]) => a.localeCompare(b))
              .map(([a, name]) => (
                <option key={a} value={a}>
                  Only in {name}
                </option>
              ))}
          </select>
        </label>
        {data.can_edit && (
          <button type="button" onClick={() => openReplace(search.trim())}>
            Change a word in every phrase
          </button>
        )}
        {data.can_edit && (
          <button type="button" onClick={() => openAdd(search.trim())}>
            Add a phrase
          </button>
        )}
      </div>
      <p className="muted" role="status">
        {rows.length.toLocaleString()} {rows.length === 1 ? 'phrase' : 'phrases'}. A phrase with a value in it, such as
        “Save 3 invoices”, is listed in parts.
      </p>
      <div className="card table-wrap">
        <table>
          <thead>
            <tr>
              <th>ErpJoy’s wording</th>
              <th>Shown in</th>
              <th>Your wording</th>
            </tr>
          </thead>
          <tbody>
            {rows.slice(0, shown).map((row) => {
              const key = keyOf(area, row.text);
              const mine = words.get(key);
              return (
                <WordRow
                  key={`${key}\n${mine ?? ''}`}
                  row={row}
                  mine={mine}
                  general={area ? words.get(keyOf('', row.text)) : undefined}
                  draft={drafts.has(key)}
                  canEdit={data.can_edit}
                  busy={busy}
                  save={(text) =>
                    save(
                      [{ area, source: row.text, words: text }],
                      text === null ? 'Back to ErpJoy’s wording' : 'Draft saved',
                    )
                  }
                />
              );
            })}
            {!rows.length && (
              <tr>
                <td colSpan={3} className="empty">
                  No phrase matches. Try one word from it.
                </td>
              </tr>
            )}
          </tbody>
        </table>
      </div>
      {rows.length > shown && (
        <div className="form-actions">
          <button type="button" onClick={() => setShown((n) => n + PAGE * 2)}>
            Show more
          </button>
        </div>
      )}
    </section>
  );
}

function WordRow({
  row,
  mine,
  general,
  draft,
  canEdit,
  busy,
  save,
}: {
  row: Row;
  mine?: string;
  general?: string;
  draft: boolean;
  canEdit: boolean;
  busy: boolean;
  save: (words: string | null) => void;
}) {
  const [text, setText] = useState(mine ?? '');
  const next = text.trim();
  const changed = next !== (mine ?? '');
  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (changed && !busy) save(next || null);
  };
  return (
    <tr>
      <td className="wrap">{row.text}</td>
      <td className="wrap muted">
        {!row.known
          ? 'Not found in the app today'
          : row.areas.length
            ? row.areas.map(areaName).join(', ')
            : 'Many places'}
      </td>
      <td>
        <form onSubmit={submit} style={{ display: 'flex', gap: 8, alignItems: 'center', minWidth: 260 }}>
          <input
            aria-label={`Your wording for ${row.text}`}
            value={text}
            maxLength={500}
            disabled={!canEdit}
            placeholder={general ?? row.text}
            onChange={(e) => setText(e.target.value)}
          />
          {changed && (
            <button className="small primary" disabled={busy}>
              Save draft
            </button>
          )}
          {!changed && draft && <span className="badge draft">Draft</span>}
          {!changed && mine !== undefined && canEdit && (
            <button type="button" className="small ghost" disabled={busy} onClick={() => save(null)}>
              Reset
            </button>
          )}
        </form>
      </td>
    </tr>
  );
}
