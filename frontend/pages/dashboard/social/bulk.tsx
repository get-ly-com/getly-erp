import Link from 'next/link';
import { ChangeEvent, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Skeleton from '@/components/Skeleton';
import SocialNav from '@/components/SocialNav';
import { PlatformMark } from '@/components/SocialForms';
import { toast } from '@/components/Toast';
import Stat from '@/components/ui/Stat';
import { api } from '@/lib/api';
import { rpc } from '@/lib/db';
import { BULK_MAX_ROWS, BULK_SAMPLE, BulkAccount, CheckedRow, checkRows, rowsFromCsv, toImportRows } from '@/lib/socialBulk';
import useSubmit from '@/lib/useSubmit';

// Bulk scheduling: paste or upload a CSV, check every row against your accounts and the networks'
// limits, then import. Rows with a date are scheduled (or sent for approval); the rest are drafts.

export default function SocialBulk() {
  return <AppShell><Bulk /></AppShell>;
}

type ImportResult = { saved: number; sent: number; failed: number; rows: { row: number; ok: boolean; post_id?: string; status?: string; note?: string | null; error?: string }[] };
const FILE_MAX_BYTES = 1024 * 1024;

function Bulk() {
  const [accounts, setAccounts] = useState<BulkAccount[] | null>(null);
  const [canEdit, setCanEdit] = useState(false);
  const [loadError, setLoadError] = useState('');
  const [text, setText] = useState('');
  const [checked, setChecked] = useState<CheckedRow[] | null>(null);
  const [problem, setProblem] = useState('');
  const [ignored, setIgnored] = useState<string[]>([]);
  const [result, setResult] = useState<{ data: ImportResult; lines: number[] } | null>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const [list, summary] = await Promise.all([api.get('/api/social-media/accounts'), api.get('/api/social-media/overview')]);
      setAccounts(list || []);
      setCanEdit(Boolean(summary.can_edit));
      setLoadError('');
    } catch (err: any) { setLoadError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const preview = (csv: string) => {
    setResult(null);
    const parsed = rowsFromCsv(csv);
    setIgnored(parsed.ignored);
    if (parsed.error) { setProblem(parsed.error); setChecked(null); return; }
    setProblem('');
    setChecked(checkRows(parsed.rows, accounts || []));
  };

  const onFile = async (e: ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    e.target.value = '';
    if (!file) return;
    if (file.size > FILE_MAX_BYTES) { setProblem('That file is over 1 MB. Split it into smaller files.'); return; }
    const content = await file.text();
    setText(content);
    preview(content);
  };

  const ready = useMemo(() => (checked || []).filter((r) => !r.errors.length), [checked]);
  const withErrors = (checked || []).length - ready.length;

  const importRows = () => run(async () => {
    if (!checked || !ready.length) return;
    try {
      const data = await rpc<ImportResult>('social', 'import_posts', { p_rows: toImportRows(checked) });
      setResult({ data, lines: ready.map((r) => r.line) });
      if (data.failed) toast.error(`${data.failed} ${data.failed === 1 ? 'row' : 'rows'} didn’t import`, { detail: 'See the list below.' });
      else toast.success(`Imported ${data.saved} ${data.saved === 1 ? 'post' : 'posts'}`);
    } catch (err: any) { toast.error('The import didn’t work', { detail: err.message }); }
  });

  if (loadError) return <div className="stack"><SocialNav /><ErrorNotice title="Your accounts didn’t load" message={loadError} onRetry={load} /></div>;

  return (
    <div className="stack">
      <SocialNav />
      <div className="page-head">
        <div>
          <h1>Bulk schedule</h1>
          <p className="muted">Plan many posts at once from a spreadsheet. Up to {BULK_MAX_ROWS} rows at a time; each one goes through the same checks as the planner.</p>
        </div>
      </div>

      {accounts === null ? <div className="card"><Skeleton height={120} /></div> : !accounts.length ? (
        <EmptyState icon="plus" title="Add an account first" line="Posts are planned for your accounts. Add or connect one, then come back." action={{ label: 'Go to Accounts', href: '/dashboard/social/accounts' }} />
      ) : !canEdit ? (
        <p className="notice">You can view posts but not add them. Ask an owner or admin for editor access.</p>
      ) : (
        <div className="card stack">
          <h2 style={{ margin: 0 }}>1. Paste or upload the CSV</h2>
          <p className="muted small" style={{ margin: 0 }}>
            Columns: <strong>text</strong> and <strong>accounts</strong> are needed; <strong>title</strong>, <strong>date</strong> (2026-12-24 09:30, your time zone),{' '}
            <strong>link</strong>, <strong>campaign</strong>, <strong>tags</strong> and <strong>notes</strong> are optional. In <strong>accounts</strong>, write handles
            (like @cafenour) or network names (like linkedin, which means every LinkedIn account), separated by commas.
            For TikTok and YouTube, the link is the public address of the video file.
          </p>
          <label>CSV
            <textarea rows={8} value={text} onChange={(e) => setText(e.target.value)} placeholder={BULK_SAMPLE} spellCheck={false} style={{ fontFamily: 'var(--font-mono, monospace)' }} />
          </label>
          <div className="form-actions" style={{ justifyContent: 'flex-start' }}>
            <button type="button" className="primary" onClick={() => preview(text)} disabled={!text.trim()}>Check rows</button>
            <label className="button" style={{ cursor: 'pointer' }}>Upload a file
              <input type="file" accept=".csv,text/csv,text/plain" onChange={onFile} className="sr-only" />
            </label>
            <button type="button" onClick={() => { setText(BULK_SAMPLE); preview(BULK_SAMPLE); }}>Use the example</button>
          </div>
          {problem && <p className="error" role="alert">{problem}</p>}
          {ignored.length > 0 && <p className="muted small">Columns we don’t use were left out: {ignored.join(', ')}.</p>}
        </div>
      )}

      {checked && !result && (
        <div className="card stack">
          <h2 style={{ margin: 0 }}>2. Check and import</h2>
          <div className="stats">
            <Stat label="Rows" value={checked.length} />
            <Stat label="Ready" value={ready.length} />
            <Stat label="With problems" value={withErrors} />
            <Stat label="Scheduled" value={ready.filter((r) => r.when).length} />
          </div>
          <div className="table-wrap">
            <table className="table">
              <caption className="sr-only">Rows from the CSV</caption>
              <thead><tr><th>Row</th><th>Post</th><th>Accounts</th><th>When</th><th>Check</th></tr></thead>
              <tbody>
                {checked.map((r) => (
                  <tr key={r.line}>
                    <td className="num">{r.line}</td>
                    <td><strong>{r.title || r.text.split('\n')[0] || '—'}</strong><div className="muted small">{r.text.slice(0, 120)}{r.text.length > 120 ? '…' : ''}</div></td>
                    <td>{r.matched.length ? r.matched.map((a) => <span key={a.id} style={{ marginRight: 6, whiteSpace: 'nowrap' }}><PlatformMark platform={a.platform} /> {a.handle}</span>) : <span className="muted">{r.accounts || '—'}</span>}</td>
                    <td>{r.when ? new Date(r.when).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' }) : <span className="muted">No date</span>}</td>
                    <td>
                      {r.errors.map((m) => <div key={m} className="error small">{m}</div>)}
                      {!r.errors.length && r.warnings.map((m) => <div key={m} className="muted small">{m}</div>)}
                      {!r.errors.length && !r.warnings.length && <span className="badge active">Ready</span>}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          {withErrors > 0 && <p className="muted small" style={{ margin: 0 }}>Rows with problems are left out. Fix them in the CSV and check again to include them.</p>}
          <div className="form-actions" style={{ justifyContent: 'flex-start' }}>
            <button type="button" className="primary" disabled={busy || !ready.length} aria-busy={busy || undefined} onClick={importRows}>
              Import {ready.length} {ready.length === 1 ? 'post' : 'posts'}
            </button>
          </div>
        </div>
      )}

      {result && (
        <div className="card stack" role="status">
          <h2 style={{ margin: 0 }}>Imported</h2>
          <div className="stats">
            <Stat label="Saved" value={result.data.saved} />
            <Stat label="Scheduled or sent for approval" value={result.data.sent} />
            <Stat label="Didn’t import" value={result.data.failed} />
          </div>
          {result.data.rows.some((r) => !r.ok || r.note) && (
            <ul style={{ margin: 0, paddingLeft: 18 }}>
              {result.data.rows.filter((r) => !r.ok || r.note).map((r) => (
                <li key={r.row}>Row {result.lines[r.row - 1] ?? r.row}: <span className={r.ok ? 'muted' : 'error'}>{r.ok ? r.note : r.error}</span></li>
              ))}
            </ul>
          )}
          <div className="form-actions" style={{ justifyContent: 'flex-start' }}>
            <Link className="button primary" href="/dashboard/social">Open the planner</Link>
            <button type="button" onClick={() => { setResult(null); setChecked(null); setText(''); }}>Import more</button>
          </div>
        </div>
      )}
    </div>
  );
}
