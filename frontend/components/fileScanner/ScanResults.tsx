import { Fragment, useMemo, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import { downloadCsv } from '@/lib/csv';
import { fileSize, resultLabel } from '@/lib/malware/browser';
import type { FileResult, Severity } from '@/lib/malware/types';
import type { ScanState } from '@/lib/malware/useFileScan';
import s from '@/styles/fileScanner.module.css';

type Show = 'problems' | 'unchecked' | 'all';
const PAGE = 100;
const SEVERITY: Record<Severity, string> = { critical: 'failed', high: 'failed', medium: 'pending', low: '' };
const ORDER = { malicious: 0, suspicious: 1, clean: 2 };

function Details({ r, onTrust }: { r: FileResult; onTrust: (r: FileResult) => void }) {
  return (
    <div className={s.detail}>
      <div>
        <h3>Threat information</h3>
        {r.findings.length === 0 && <p className="muted">{r.trusted ? 'You marked this file as trusted.' : r.partial ? `${r.partial}.` : 'Nothing found.'}</p>}
        {r.findings.map((f) => (
          <div key={f.rule} className={s.threat}>
            <span className={`badge ${SEVERITY[f.severity]}`}>{f.severity}</span> <strong>{f.title}</strong>
            <span className="muted">{f.line ? `, line ${f.line}` : ''}{f.matches > 1 ? `, found ${f.matches >= 99 ? '99 or more' : f.matches} times` : ''}</span>
            <p className="muted">{f.why}</p>
            {f.excerpt && <pre>{f.excerpt}</pre>}
          </div>
        ))}
      </div>
      <div>
        <h3>File details</h3>
        <dl className={s.facts}>
          <dt>Size</dt><dd>{fileSize(r.stats.size)}</dd>
          <dt>Really is</dt><dd>{r.stats.kind}</dd>
          {r.stats.lines !== null && <><dt>Lines</dt><dd>{r.stats.lines.toLocaleString('en')}</dd></>}
          {r.stats.modified && <><dt>Last changed</dt><dd>{new Date(r.stats.modified).toLocaleString()}</dd></>}
          {r.stats.permissions && <><dt>Permissions</dt><dd>{r.stats.permissions}</dd></>}
          <dt>Randomness</dt><dd>{r.stats.entropy.toFixed(2)} of 8{r.stats.entropy > 7.5 ? ' (packed or encrypted)' : ''}</dd>
          <dt>SHA-256</dt><dd className={s.path}>{r.stats.sha256}</dd>
        </dl>
        {r.findings.length > 0 && <p><button type="button" className="small" onClick={() => onTrust(r)}>Trust this file</button></p>}
      </div>
    </div>
  );
}

const report = (state: ScanState) => [
  ['File', 'Result', 'Threat', 'Severity', 'Line', 'Why', 'Size (bytes)', 'SHA-256', 'Not checked'],
  ...(state.stopped || state.incomplete ? [[`This scan did not cover every file: ${state.done} of ${state.total}${state.incomplete ? ' listed, and more were not listed' : ''}`]] : []),
  ...state.results.filter((r) => r.findings.length || r.partial).flatMap((r) => (r.findings.length ? r.findings : [null]).map((f) =>
    [r.path, resultLabel(r)[0], f?.title, f?.severity, f?.line, f?.why, r.stats.size, r.stats.sha256, r.partial])),
  ...state.failed.map((f) => [f.path, 'Not checked', null, null, null, null, null, null, f.error])
];

export default function ScanResults({ state, onTrust }: { state: ScanState; onTrust: (r: FileResult) => void }) {
  const [show, setShow] = useState<Show>('problems');
  const [open, setOpen] = useState<string | null>(null);
  const [shown, setShown] = useState(PAGE);
  const problems = useMemo(() => state.results.filter((r) => r.verdict !== 'clean'), [state.results]);
  const partly = useMemo(() => state.results.filter((r) => r.partial), [state.results]);
  const unchecked = partly.length + state.failed.length;
  const rows = useMemo(() => {
    const list = show === 'problems' ? problems : show === 'unchecked' ? partly : state.results;
    return list.map((r, i) => ({ r, key: `${r.path}#${i}` })).sort((a, b) => ORDER[a.r.verdict] - ORDER[b.r.verdict]);
  }, [show, problems, partly, state.results]);
  const tabs: [Show, string][] = [['problems', `Found (${problems.length})`], ['unchecked', `Not fully checked (${unchecked})`], ['all', `All files (${state.results.length})`]];

  return (
    <div className="card">
      <div className="page-head">
        <div className="tabs" role="tablist" aria-label="Results">
          {tabs.map(([key, label]) => (
            <button key={key} type="button" role="tab" aria-selected={show === key} className={show === key ? 'active' : ''} onClick={() => { setShow(key); setShown(PAGE); }}>{label}</button>
          ))}
        </div>
        {state.phase === 'done' && problems.length + unchecked > 0 && (
          <button type="button" onClick={() => downloadCsv(`file-scan-${new Date().toISOString().slice(0, 10)}.csv`, report(state))}>Download report</button>
        )}
      </div>
      {show === 'unchecked' && state.failed.length > 0 && (
        <ul>{state.failed.slice(0, PAGE).map((f) => <li key={f.path}><span className={s.path}>{f.path}</span>: {f.error}</li>)}
          {state.failed.length > PAGE && <li>and {state.failed.length - PAGE} more, listed in the report</li>}</ul>
      )}
      {rows.length === 0 ? (state.phase === 'done' && !(show === 'unchecked' && unchecked) && (
        show === 'problems'
          ? <EmptyState compact tone={unchecked || state.stopped || state.incomplete ? 'plain' : 'done'} icon="check" title="Nothing found"
            line={unchecked || state.stopped || state.incomplete ? 'Nothing was found in the files that were checked. Some files were not checked.' : 'No file matched anything the scanner looks for.'} />
          : <p className="muted">Nothing to show.</p>
      )) : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>File</th><th>Result</th><th>Main threat</th><th className="num">Size</th><th><span className="sr-only">Details</span></th></tr></thead>
            <tbody>
              {rows.slice(0, shown).map(({ r, key }) => (
                <Fragment key={key}>
                  <tr>
                    <td className="wrap"><span className={s.path}>{r.path}</span>{r.partial && <div className="muted small">{r.partial}</div>}</td>
                    <td><span className={`badge ${resultLabel(r)[1]}`}>{resultLabel(r)[0]}</span></td>
                    <td className="wrap">{r.findings[0]?.title || ''}{r.findings.length > 1 && <span className="muted"> and {r.findings.length - 1} more</span>}</td>
                    <td className="num">{fileSize(r.stats.size)}</td>
                    <td><button type="button" className="ghost small" aria-expanded={open === key} aria-label={`${open === key ? 'Hide' : 'Show'} details of ${r.path}`} onClick={() => setOpen(open === key ? null : key)}>{open === key ? 'Hide' : 'Details'}</button></td>
                  </tr>
                  {open === key && <tr><td colSpan={5}><Details r={r} onTrust={onTrust} /></td></tr>}
                </Fragment>
              ))}
            </tbody>
          </table>
          {rows.length > shown && <p><button type="button" onClick={() => setShown(shown + PAGE)}>Show {Math.min(PAGE, rows.length - shown)} more</button></p>}
        </div>
      )}
    </div>
  );
}
