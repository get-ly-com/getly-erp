import { useCallback, useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { HelpFeedbackReport, helpFeedbackApi } from '@/lib/help';
import a from '@/styles/access.module.css';

// Platform admin: what people said about the help articles ("Was this helpful?") and what they searched for in Help
// without finding anything (migration 1610). Hidden until that migration is applied.
export default function PlatformHelpFeedback({ onWrite }: { onWrite: (title: string) => void }) {
  const [data, setData] = useState<HelpFeedbackReport | null>(null);
  const [hidden, setHidden] = useState(false);
  const [busy, setBusy] = useState('');

  const load = useCallback(() => helpFeedbackApi.adminReport().then(setData).catch(() => setHidden(true)), []);
  useEffect(() => { load(); }, [load]);

  if (hidden || !data) return null;

  const clear = async (query: string) => {
    setBusy(query);
    try { await helpFeedbackApi.adminClearMiss(query); await load(); } catch (err: any) { toast.error(err.message); } finally { setBusy(''); }
  };
  const empty = !data.articles.length && !data.misses.length;

  return (
    <div className="card">
      <div className={a.section}>
        <h2>What people say about help</h2>
        {empty ? (
          <p className="muted" style={{ margin: 0 }}>
            No answers yet. People can mark each article helpful or not in the Help drawer, and searches that find nothing are counted here.
          </p>
        ) : (
          <>
            <h3 style={{ margin: 0 }}>Searches that found nothing</h3>
            {data.misses.length === 0 ? <p className="muted small" style={{ margin: 0 }}>None so far.</p> : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Search</th><th>Times</th><th>Last searched</th><th /></tr></thead>
                  <tbody>
                    {data.misses.map((m) => (
                      <tr key={m.query}>
                        <td><strong>{m.query}</strong></td>
                        <td>{m.hits}</td>
                        <td>{formatDate(m.last_at)}</td>
                        <td style={{ whiteSpace: 'nowrap' }}>
                          <button className="small ghost" onClick={() => onWrite(m.query)}>Write an article</button>{' '}
                          <button className="small ghost" disabled={busy === m.query} onClick={() => clear(m.query)}>Clear</button>
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}

            <h3 style={{ margin: 0 }}>Was this helpful?</h3>
            {data.articles.length === 0 ? <p className="muted small" style={{ margin: 0 }}>No answers yet.</p> : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Article</th><th>Yes</th><th>No</th><th>Last answer</th></tr></thead>
                  <tbody>
                    {data.articles.map((r) => (
                      <tr key={r.slug}>
                        <td><strong>{r.title}</strong><div className="muted small">{r.category}</div></td>
                        <td>{r.yes}</td>
                        <td>{r.no > 0 ? <span className="badge pending">{r.no}</span> : 0}</td>
                        <td>{formatDate(r.last_at)}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}

            {data.notes.length > 0 && (
              <>
                <h3 style={{ margin: 0 }}>Latest notes</h3>
                <ul style={{ margin: 0, paddingLeft: 18, display: 'grid', gap: 6 }}>
                  {data.notes.map((n, i) => (
                    <li key={`${n.slug}-${i}`}>
                      <span>{n.note}</span>
                      <div className="muted small">{n.title} · {n.helpful ? 'helpful' : 'not helpful'} · {formatDate(n.at)}</div>
                    </li>
                  ))}
                </ul>
              </>
            )}
          </>
        )}
      </div>
    </div>
  );
}
