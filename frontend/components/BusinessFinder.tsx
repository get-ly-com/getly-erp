import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';

// "Type your business": one box that matches any wording to one of the 1,475 industries and
// sub-industries, so the company gets that exact business's template (catalogue, accounts,
// best practices, go-live steps) on top of its industry pack.

export type IndustryHit = { code: string; name: string; level: number; pack: string | null; path: string; score: number };

export default function BusinessFinder({ value, onPick, autoFocus }: { value?: string | null; onPick: (hit: IndustryHit) => void; autoFocus?: boolean }) {
  const [text, setText] = useState('');
  const [hits, setHits] = useState<IndustryHit[]>([]);
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    const q = text.trim();
    if (q.length < 2) { setHits([]); return; }
    let live = true;
    setBusy(true);
    const t = setTimeout(() => {
      rpc<IndustryHit[]>('core', 'find_industry', { p_text: q }, false)
        .then((h) => { if (live) setHits((h || []).filter((x) => x.pack)); })
        .catch(() => { if (live) setHits([]); })
        .finally(() => { if (live) setBusy(false); });
    }, 220);
    return () => { live = false; clearTimeout(t); };
  }, [text]);

  return (
    <div className="stack" style={{ gap: 6 }}>
      <label htmlFor="biz-finder" className="small"><strong>What does your business do?</strong> <span className="muted">Type it in your own words: date farm, dental clinic, HVAC contractor, bakery…</span></label>
      <input id="biz-finder" type="search" autoFocus={autoFocus} value={text} onChange={(e) => setText(e.target.value)}
        placeholder="Type your business" autoComplete="off" aria-describedby="biz-finder-status" />
      <span id="biz-finder-status" className="sr-only" role="status" aria-live="polite">{busy ? 'Searching' : `${hits.length} matches`}</span>
      {hits.length > 0 && (
        <ul style={{ listStyle: 'none', margin: 0, padding: 0, display: 'grid', gap: 4 }}>
          {hits.map((h, i) => (
            <li key={h.code}>
              <button type="button" className={`small ${value === h.code ? 'primary' : i === 0 ? '' : 'ghost'}`} aria-pressed={value === h.code}
                onClick={() => onPick(h)} style={{ width: '100%', justifyContent: 'space-between', display: 'flex', textAlign: 'left', gap: 8 }}>
                <span><strong>{h.name}</strong> <span className="muted small">{h.path}</span></span>
                <span className="muted small">{value === h.code ? 'Selected' : i === 0 ? 'Best match' : 'Pick'}</span>
              </button>
            </li>
          ))}
        </ul>
      )}
      {text.trim().length >= 2 && !busy && hits.length === 0 && <p className="muted small">No close match. Try a broader word, like clinic, farm, shop or software.</p>}
    </div>
  );
}
