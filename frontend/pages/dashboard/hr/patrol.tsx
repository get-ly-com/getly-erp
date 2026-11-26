import { FormEvent, useEffect, useRef, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Link from 'next/link';
import { useRouter } from 'next/router';
import AppShell from '@/components/AppShell';
import { ScanWithCamera } from '@/components/BarcodeScanner';
import { when } from '@/components/SectorKit';
import { rpc } from '@/lib/db';

export default function HrPatrol() {
  return <AppShell><PatrolApp /></AppShell>;
}

// Opened by scanning a checkpoint QR (/dashboard/hr/patrol?c=CODE). Logs the scan once, for the signed-in guard.
function PatrolApp() {
  const router = useRouter();
  const [result, setResult] = useState<any>(null);
  const [problem, setProblem] = useState('');
  const [code, setCode] = useState('');
  const done = useRef<string | null>(null);
  const log = async (raw: string) => {
    const c = (raw.includes('c=') ? new URL(raw, window.location.origin).searchParams.get('c') || '' : raw).trim();
    if (!c || done.current === c) return;
    done.current = c;
    try { setResult(await rpc('hr', 'sg_scan', { p_code: c, p_note: null })); setProblem(''); } catch (err: any) { setProblem(err.message); done.current = null; }
  };
  useEffect(() => {
    if (router.isReady && typeof router.query.c === 'string') log(router.query.c);
  }, [router.isReady, router.query.c]); // eslint-disable-line react-hooks/exhaustive-deps
  return (
    <div className="stack">
      <div className="page-head"><div><h1>Patrol check</h1><p className="muted">Scan the QR at each checkpoint as you pass it.</p></div></div>
      {result && <div className="card"><h2>Logged: {result.checkpoint}</h2><p>{result.site} · {when(result.scanned_at)}</p></div>}
      {problem && <ErrorNotice message={problem} onRetry={() => window.location.reload()} />}
      <form className="card form-grid" onSubmit={(e: FormEvent) => { e.preventDefault(); done.current = null; log(code); }}>
        <label>Checkpoint code<input value={code} onChange={(e) => setCode(e.target.value)} placeholder="CP..." /></label>
        <div className="form-actions"><button type="submit">Log</button><ScanWithCamera onCode={(c) => { done.current = null; log(c); }} label="Scan next" /></div>
      </form>
      <p><Link href="/dashboard/hr/security">Back to guarding</Link></p>
    </div>
  );
}
