import Link from 'next/link';
import { Fragment, useEffect, useState } from 'react';
import Segmented from '@/components/ui/Segmented';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import d from '@/styles/docs.module.css';

// Search across the company's own knowledge (migration 3000): knowledge base pages, files, contracts and CRM
// activity notes. Postgres full text plus similar-title matching; every result links back to where it came from.
// It runs as the signed-in person, so they only find what they could already open.

type Source = 'kb' | 'file' | 'contract' | 'crm';
type Hit = { source: Source; id: string; title: string; link: string; updated_at: string | null; detail: string | null; matched: string; snippet: string; rank: number };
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

  useEffect(() => {
    const words = q.trim();
    if (words.length < 2) { setRes(null); setError(''); return; }
    let live = true;
    const timer = setTimeout(() => {
      setLoading(true);
      rpc<Result>('core', 'knowledge_search', { p_query: words, p_sources: filter === 'all' ? null : [filter], p_limit: 30 })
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
          Matches words and similar titles (so small typos in a title still find it). Files are searched by name and tags, and by their text once it has been read.
          Meaning-based (semantic) search needs a database extension, pgvector, that the owner can enable later; it is not on.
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
                    {[h.detail ? String(h.detail).replace(/_/g, ' ') : null, `matched in ${h.matched}`, h.updated_at ? `updated ${formatDate(h.updated_at)}` : null].filter(Boolean).join(' · ')}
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
