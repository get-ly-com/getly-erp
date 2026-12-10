import Link from 'next/link';
import { Fragment, useEffect, useState } from 'react';
import Segmented from '@/components/ui/Segmented';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import d from '@/styles/docs.module.css';

// Search across the company's own knowledge (migration 3000): knowledge base pages, files, contracts and CRM
// activity notes. Postgres full text plus similar-title matching, plus meaning-based matches (migration 3080: pgvector,
// embeddings from the gte-small model inside Supabase, edge function knowledge-embed; no outside AI provider).
// Every result links back to where it came from. It runs as the signed-in person, so they only find what they could already open.

type Source = 'kb' | 'file' | 'contract' | 'crm';
type Hit = { source: Source; id: string; title: string; link: string; updated_at: string | null; detail: string | null; matched: string; snippet: string; rank: number; meaning?: number | null };
type Status = { pieces: number; ready: number; waiting: number; last_indexed: string | null };

// The query's embedding, or null if the embedder can't be reached (keyword search still runs)
const embedCache = new Map<string, string | null>();
async function embedQuery(text: string): Promise<string | null> {
  const key = text.toLowerCase();
  if (embedCache.has(key)) return embedCache.get(key)!;
  try {
    const { data, error } = await getSupabase().functions.invoke('knowledge-embed', { body: { mode: 'query', text } });
    const v = !error && typeof data?.embedding === 'string' ? data.embedding : null;
    if (v) embedCache.set(key, v);
    return v;
  } catch { return null; }
}
type Result = { query: string; results: Hit[]; counts: Partial<Record<Source, number>>; semantic: boolean };

const SOURCE: Record<Source, string> = { kb: 'Knowledge base', file: 'File', contract: 'Contract', crm: 'CRM activity' };
type Filter = 'all' | Source;
const FILTERS: { value: Filter; label: string }[] = [
  { value: 'all', label: 'Everything' }, { value: 'kb', label: 'Pages' }, { value: 'file', label: 'Files' },
  { value: 'contract', label: 'Contracts' }, { value: 'crm', label: 'CRM' }
];

// Matches come back marked with << >>; turn them into highlights without trusting any HTML
function Snippet({ text }: { text: string }) {
  const parts = (text || '').split(/(<<|>>)/);
  let on = false;
  return (
    <span className={d.snippet}>
      {parts.map((part, n) => {
        if (part === '<<') { on = true; return null; }
        if (part === '>>') { on = false; return null; }
        return on ? <mark key={n}>{part}</mark> : <Fragment key={n}>{part}</Fragment>;
      })}
    </span>
  );
}

export default function KnowledgeSearch() {
  const [q, setQ] = useState('');
  const [filter, setFilter] = useState<Filter>('all');
  const [res, setRes] = useState<Result | null>(null);
  const [error, setError] = useState('');
  const [off, setOff] = useState(false);
  const [loading, setLoading] = useState(false);
  const [status, setStatus] = useState<Status | null>(null);

  useEffect(() => { rpc<Status>('core', 'knowledge_semantic_status').then(setStatus).catch(() => setStatus(null)); }, []);

  useEffect(() => {
    const words = q.trim();
    if (words.length < 2) { setRes(null); setError(''); return; }
    let live = true;
    const timer = setTimeout(() => {
      setLoading(true);
      embedQuery(words)
        .then((emb) => rpc<Result>('core', 'knowledge_search', { p_query: words, p_sources: filter === 'all' ? null : [filter], p_limit: 30, p_embedding: emb }))
        .then((r) => { if (live) { setRes(r); setError(''); } })
        .catch((err: any) => { if (!live) return; if (err?.status === 501) setOff(true); else setError(err.message); })
        .finally(() => { if (live) setLoading(false); });
    }, 300);
    return () => { live = false; clearTimeout(timer); };
  }, [q, filter]);

  if (off) {
    return <div className="card"><p className="muted" style={{ margin: 0 }}>Search across everything isn’t switched on yet. Each section’s own search still works.</p></div>;
  }

  return (
    <div className="stack">
      <div className="card" style={{ display: 'grid', gap: 10 }}>
        <input type="search" aria-label="Search your company’s knowledge" placeholder="Search pages, files, contracts and CRM notes" value={q} onChange={(e) => setQ(e.target.value)} autoFocus />
        <Segmented<Filter> label="Search in" size="sm" value={filter} onChange={setFilter} options={FILTERS} />
        <p className="muted small" style={{ margin: 0 }}>
          Matches words, similar titles (so small typos in a title still find it) and meaning, so a record can turn up even when it uses different words.
          Files are searched by name and tags, and by their text once it has been read. The meaning index is built inside ErpJoy; no outside AI service sees your text.
          {status && status.pieces > 0 && (status.waiting > 0
            ? ` Meaning index: ${status.ready} of ${status.pieces} pieces ready, the rest within a few minutes.`
            : ' Meaning index is up to date.')}
        </p>
      </div>

      {error && <div className="card"><p className="muted" style={{ margin: 0 }}>{error}</p></div>}

      {res && (
        <div className="card">
          <p className="muted small" role="status" aria-live="polite" style={{ marginTop: 0 }}>
            {loading ? 'Searching…' : res.results.length === 0 ? `Nothing you can open mentions “${res.query}”.`
              : `${res.results.length} result${res.results.length === 1 ? '' : 's'} for “${res.query}”`}
            {!loading && res.results.length > 0 && ` · ${(Object.keys(res.counts) as Source[]).map((k) => `${SOURCE[k]}: ${res.counts[k]}`).join(', ')}`}
          </p>
          {res.results.length > 0 && (
            <ul className="plain" style={{ display: 'grid', gap: 12, margin: 0 }}>
              {res.results.map((h) => (
                <li key={`${h.source}-${h.id}`} style={{ display: 'grid', gap: 2 }}>
                  <span><span className="badge">{SOURCE[h.source]}</span> <Link href={h.link}><b>{h.title}</b></Link></span>
                  {h.snippet && <Snippet text={h.snippet} />}
                  <span className="muted small">
                    {[h.detail ? String(h.detail).replace(/_/g, ' ') : null, h.matched === 'meaning' ? 'matched by meaning' : `matched in ${h.matched}`, h.updated_at ? `updated ${formatDate(h.updated_at)}` : null].filter(Boolean).join(' · ')}
                  </span>
                </li>
              ))}
            </ul>
          )}
        </div>
      )}
    </div>
  );
}
