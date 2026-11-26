import { ChangeEvent, useCallback, useEffect, useRef, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

type Market = {
  currency: string; location: string | null; count: number; locations: string[]; other_currency: number;
  sources: { source: string | null; rows: number; as_of: string | null }[];
  bands: { grade_id: string; code: string; name: string | null; min: number | null; mid: number | null; max: number | null;
    market_p25: number | null; market_p50: number | null; market_p75: number | null; matches: number; mid_vs_market: number | null }[];
  people: { employee_id: string; name: string; job_title: string | null; grade_code: string | null; annual: number | null;
    market_p25: number | null; market_p50: number | null; market_p75: number | null; matched_on: string | null; market_compa: number | null }[];
};

const COLUMNS = ['role', 'level', 'location', 'p25', 'p50', 'p75', 'source', 'date', 'currency'];
const ALIASES: Record<string, string> = { title: 'role', job: 'role', job_title: 'role', grade: 'level', city: 'location', country: 'location',
  median: 'p50', '25th': 'p25', '50th': 'p50', '75th': 'p75', as_of: 'date', survey: 'source' };

// Small CSV reader: handles quoted fields, commas and new lines inside quotes
export function parseCsv(text: string): string[][] {
  const rows: string[][] = [];
  let row: string[] = [];
  let cell = '';
  let quoted = false;
  for (let i = 0; i < text.length; i += 1) {
    const ch = text[i];
    if (quoted) {
      if (ch === '"' && text[i + 1] === '"') { cell += '"'; i += 1; } else if (ch === '"') quoted = false; else cell += ch;
    } else if (ch === '"') quoted = true;
    else if (ch === ',') { row.push(cell); cell = ''; } else if (ch === '\n' || ch === '\r') {
      if (ch === '\r' && text[i + 1] === '\n') i += 1;
      row.push(cell); cell = '';
      if (row.some((c) => c.trim() !== '')) rows.push(row);
      row = [];
    } else cell += ch;
  }
  row.push(cell);
  if (row.some((c) => c.trim() !== '')) rows.push(row);
  return rows;
}

const ratio = (n: number | null) => (n === null ? '—' : `${Number(n).toFixed(2)}${n < 0.9 ? ' · below market' : n > 1.1 ? ' · above market' : ''}`);
const clean = (v: string) => v.replace(/[^0-9.\-]/g, '');

export default function CompBenchmarks({ canEdit }: { canEdit: boolean }) {
  const [data, setData] = useState<Market | null>(null);
  const [error, setError] = useState('');
  const [location, setLocation] = useState('');
  const [replace, setReplace] = useState(false);
  const file = useRef<HTMLInputElement>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      setData(await rpc<Market>('comp', 'market_view', { p_location: location || null }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [location]);
  useEffect(() => { load(); }, [load]);

  const onFile = (event: ChangeEvent<HTMLInputElement>) => {
    const picked = event.target.files?.[0];
    event.target.value = '';
    if (!picked) return;
    return run(async () => {
      try {
        const rows = parseCsv(await picked.text());
        if (rows.length < 2) throw new Error('The file needs a header row and at least one row of data');
        const header = rows[0].map((h) => {
          const key = h.trim().toLowerCase().replace(/^﻿/, '').replace(/[\s-]+/g, '_');
          return ALIASES[key] || key;
        });
        if (!header.includes('role') || !header.includes('p50')) throw new Error('The header row needs at least role and p50 columns');
        const body = rows.slice(1).map((cells) => {
          const out: Record<string, string> = {};
          header.forEach((h, i) => {
            if (!COLUMNS.includes(h)) return;
            const value = (cells[i] || '').trim();
            out[h] = ['p25', 'p50', 'p75'].includes(h) ? clean(value) : value;
          });
          return out;
        });
        const result = await rpc<{ imported: number }>('comp', 'import_benchmarks', { p_rows: body, p_replace: replace });
        toast.success(`Imported ${result.imported} benchmark${result.imported === 1 ? '' : 's'}`);
        await load();
      } catch (err: any) {
        toast.error('Could not import that file', { detail: err.message });
      }
    });
  };

  const clearSource = async (source: string | null) => {
    if (!(await confirmDialog(`Remove all benchmarks${source ? ` from ${source}` : ' with no source'}?`))) return;
    return run(async () => {
      try {
        const res = await rpc<{ removed: number }>('comp', 'clear_benchmarks', { p_source: source || '' });
        toast.success(`Removed ${res.removed} rows`);
        await load();
      } catch (err: any) {
        toast.error('Could not remove them', { detail: err.message });
      }
    });
  };

  if (!data) return error ? <p className="error">{error}</p> : null;
  const cur = data.currency;
  const matched = data.people.filter((p) => p.market_compa !== null);
  const avg = matched.length ? matched.reduce((s, p) => s + Number(p.market_compa), 0) / matched.length : null;

  return (
    <div className="card stack">
      <div className="page-head" style={{ margin: 0 }}>
        <div>
          <h2 style={{ margin: 0 }}>Market benchmarks</h2>
          <p className="muted" style={{ margin: 0 }}>Import salary survey data you already have as a CSV and see how your bands and people compare. Market ratio is pay ÷ market median (p50).</p>
        </div>
        <div className="row-actions">
          {data.locations.length > 0 && (
            <select aria-label="Location" value={location} onChange={(e) => setLocation(e.target.value)}>
              <option value="">All locations</option>
              {data.locations.map((l) => <option key={l} value={l}>{l}</option>)}
            </select>
          )}
          {canEdit && (
            <>
              <label className="small" style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
                <input type="checkbox" checked={replace} onChange={(e) => setReplace(e.target.checked)} /> Replace existing
              </label>
              <button className="primary" disabled={busy} onClick={() => file.current?.click()}>Import CSV</button>
              <input ref={file} type="file" hidden accept=".csv,text/csv" onChange={onFile} />
            </>
          )}
        </div>
      </div>

      {data.count === 0 ? (
        <EmptyState compact icon="money" title="No market data yet"
          line="Upload a CSV with the columns role, level, location, p25, p50, p75, source, date (and currency if it is not yours). Level matches your grade codes or names." />
      ) : (
        <>
          <p style={{ margin: 0 }}>
            <strong>{data.count}</strong> benchmark rows · <strong>{matched.length}</strong> of {data.people.length} people matched · average market ratio <strong>{avg === null ? '—' : avg.toFixed(2)}</strong>
            {data.other_currency > 0 && <span className="muted"> · {data.other_currency} rows in another currency are not compared</span>}
          </p>
          <div className="muted small">
            {data.sources.map((s) => (
              <span key={s.source || 'none'} style={{ marginRight: 12 }}>
                {s.source || 'No source'}: {s.rows} rows{s.as_of ? `, ${formatDate(s.as_of)}` : ''}
                {canEdit && <button type="button" className="ghost small" disabled={busy} onClick={() => clearSource(s.source)}>Remove</button>}
              </span>
            ))}
          </div>

          <div className="table-wrap">
            <h3>Pay bands vs market</h3>
            <table>
              <thead><tr><th>Grade</th><th className="num">Band mid</th><th className="num">Market p25</th><th className="num">Market p50</th><th className="num">Market p75</th><th className="num">Mid ÷ market</th></tr></thead>
              <tbody>
                {data.bands.map((b) => (
                  <tr key={b.grade_id}>
                    <td><strong>{b.code}</strong> {b.name && <span className="muted">{b.name}</span>}</td>
                    <td className="num">{b.mid === null ? '—' : money(b.mid, cur)}</td>
                    <td className="num">{b.market_p25 === null ? '—' : money(b.market_p25, cur)}</td>
                    <td className="num">{b.market_p50 === null ? <span className="muted">No match</span> : money(b.market_p50, cur)}</td>
                    <td className="num">{b.market_p75 === null ? '—' : money(b.market_p75, cur)}</td>
                    <td className="num">{ratio(b.mid_vs_market === null ? null : Number(b.mid_vs_market))}</td>
                  </tr>
                ))}
                {data.bands.length === 0 && <tr><td colSpan={6} className="empty">Add grades above to compare bands.</td></tr>}
              </tbody>
            </table>
          </div>

          <div className="table-wrap">
            <h3>People vs market</h3>
            <table>
              <thead><tr><th>Employee</th><th className="num">Annual pay</th><th className="num">Market p25</th><th className="num">Market p50</th><th className="num">Market p75</th><th className="num">Market ratio</th></tr></thead>
              <tbody>
                {data.people.map((p) => (
                  <tr key={p.employee_id}>
                    <td>{p.name} <span className="muted">{[p.job_title, p.grade_code].filter(Boolean).join(' · ')}</span></td>
                    <td className="num">{p.annual ? money(p.annual, cur) : <span className="muted">No pay set</span>}</td>
                    <td className="num">{p.market_p25 === null ? '—' : money(p.market_p25, cur)}</td>
                    <td className="num">{p.market_p50 === null ? <span className="muted">No match</span> : money(p.market_p50, cur)}</td>
                    <td className="num">{p.market_p75 === null ? '—' : money(p.market_p75, cur)}</td>
                    <td className="num">{ratio(p.market_compa === null ? null : Number(p.market_compa))}</td>
                  </tr>
                ))}
              </tbody>
            </table>
            <p className="muted small">People match on job title = role, and on level when the row has one (grade code, grade name or job level).</p>
          </div>
        </>
      )}
    </div>
  );
}
