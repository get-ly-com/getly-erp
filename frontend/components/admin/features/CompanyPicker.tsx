import { useEffect, useRef, useState } from 'react';
import { CompanyHit, featuresApi } from '@/lib/platformFeatures';

// Find a company by name (2+ letters) or paste its id. Platform admins only; the database refuses everyone else.
export default function CompanyPicker({ id, label, value, onPick }: {
  id: string; label: string; value: CompanyHit | null; onPick: (hit: CompanyHit | null) => void;
}) {
  const [q, setQ] = useState('');
  const [hits, setHits] = useState<CompanyHit[]>([]);
  const [note, setNote] = useState('');
  const seq = useRef(0);

  useEffect(() => {
    const text = q.trim();
    if (text.length < 2) { seq.current += 1; setHits([]); setNote(''); return; }
    const mine = ++seq.current;
    const timer = setTimeout(() => {
      featuresApi.findCompany(text)
        .then((r) => { if (mine === seq.current) { setHits(r); setNote(r.length ? '' : 'No company matches.'); } })
        .catch((err) => { if (mine === seq.current) { setHits([]); setNote(err instanceof Error ? err.message : 'Search failed'); } });
    }, 250);
    return () => clearTimeout(timer);
  }, [q]);

  if (value) {
    return (
      <div className="small">
        <span className="muted">{label}: </span><strong>{value.company}</strong>{!value.active && <span className="muted"> (inactive)</span>}
        {' '}<button type="button" className="link" onClick={() => onPick(null)}>Change</button>
      </div>
    );
  }
  return (
    <div className="stack" style={{ gap: 4 }}>
      <label htmlFor={id}>{label}
        <input id={id} value={q} placeholder="Company name or id" autoComplete="off" onChange={(e) => setQ(e.target.value)} aria-describedby={`${id}-note`} />
      </label>
      <span id={`${id}-note`} className="muted small" role="status">{note}</span>
      {hits.length > 0 && (
        <ul style={{ listStyle: 'none', margin: 0, padding: 0 }}>
          {hits.map((h) => (
            <li key={h.tenant_id}>
              <button type="button" className="link" onClick={() => { onPick(h); setQ(''); setHits([]); }}>
                {h.company}{!h.active && ' (inactive)'}
              </button>
            </li>
          ))}
        </ul>
      )}
    </div>
  );
}
