import { useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Skeleton from '@/components/Skeleton';
import { askServer } from '@/lib/malware/browser';
import { checkPhp } from '@/lib/malware/phpCheck';
import type { HostCheck } from '@/lib/malware/server';
import s from '@/styles/fileScanner.module.css';

function ThisServer() {
  const [checks, setChecks] = useState<HostCheck[] | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(() => {
    setError('');
    askServer<{ checks: HostCheck[] }>({ action: 'host' }).then((r) => setChecks(r.checks)).catch((e) => setError(e.message));
  }, []);
  useEffect(() => { load(); }, [load]);
  return (
    <div className={`card stack ${s.panel}`}>
      <h2>ErpJoy’s server</h2>
      <ErrorNotice title="Could not check the server" message={error} onRetry={load} />
      {!checks && !error && <Skeleton width="100%" height={160} />}
      {checks && (
        <div className="table-wrap"><table>
          <thead><tr><th>Check</th><th>Result</th><th>What it means</th></tr></thead>
          <tbody>{checks.map((c) => (
            <tr key={c.name}><td className="wrap">{c.name}</td><td><span className={`badge ${c.ok ? 'approved' : 'pending'}`}>{c.ok ? 'Good' : 'Look at this'}</span></td><td className="wrap muted">{c.detail}</td></tr>
          ))}</tbody>
        </table></div>
      )}
    </div>
  );
}

function PhpHost() {
  const [text, setText] = useState('');
  const report = text.trim() ? checkPhp(text) : null;
  return (
    <div className={`card stack ${s.panel}`}>
      <h2>A PHP website</h2>
      <p className="muted">ErpJoy runs no PHP. To check another site’s host, paste its php.ini file or the text of its phpinfo() page. It stays in this browser.</p>
      <label>php.ini or phpinfo() text
        <textarea rows={6} spellCheck={false} value={text} placeholder="disable_functions = exec,shell_exec" onChange={(e) => setText(e.target.value)} />
      </label>
      {report && !report.found && <p className="notice">There is no disable_functions line in this text. If this is the whole file, every function below is switched on.</p>}
      {report && (
        <>
          <p><strong>{report.enabled.length} risky {report.enabled.length === 1 ? 'function is' : 'functions are'} switched on</strong>, {report.disabled.length} switched off.</p>
          {report.settings.length > 0 && (
            <div className="table-wrap"><table>
              <thead><tr><th>Setting</th><th>Value</th><th>Result</th><th>Advice</th></tr></thead>
              <tbody>{report.settings.map((x) => (
                <tr key={x.name}><td>{x.name}</td><td className="wrap">{x.value}</td><td><span className={`badge ${x.ok ? 'approved' : 'pending'}`}>{x.ok ? 'Good' : 'Look at this'}</span></td><td className="wrap muted">{x.ok ? '' : x.advice}</td></tr>
              ))}</tbody>
            </table></div>
          )}
          <div className="table-wrap"><table>
            <thead><tr><th>Function</th><th>Status</th><th>What it can do</th></tr></thead>
            <tbody>
              {report.enabled.map((f) => <tr key={f.name}><td>{f.name}</td><td><span className={`badge ${f.risk === 'high' ? 'failed' : 'pending'}`}>{f.risk === 'high' ? 'On, high risk' : 'On'}</span></td><td className="wrap muted">{f.what}</td></tr>)}
              {report.disabled.map((f) => <tr key={f.name}><td>{f.name}</td><td><span className="badge approved">Off</span></td><td className="wrap muted">{f.what}</td></tr>)}
            </tbody>
          </table></div>
          <p>To switch off the high-risk ones, put this line in php.ini and restart PHP. Check first that the site doesn’t use them.</p>
          <pre style={{ whiteSpace: 'pre-wrap', overflowWrap: 'anywhere', margin: 0 }}>{report.suggestion}</pre>
        </>
      )}
    </div>
  );
}

export default function SecurityTab() {
  return <div className={`stack ${s.panel}`}><ThisServer /><PhpHost /></div>;
}
