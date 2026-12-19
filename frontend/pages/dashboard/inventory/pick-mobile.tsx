import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useMemo, useRef, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import CountCamera from '@/components/CountCamera';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { PickPill, call, useProcure } from '@/components/OpsKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { queryId } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

// Phone picking (8160): one pick list on a phone, one line at a time in bin order. Scan with a handheld scanner,
// the camera, or type the code. Each scan is checked (right item? too many?) and logged for the warehouse dashboard.
// What was picked is saved with the same save_picks the desk screen uses.

type Line = { id: string; line_no: number; sku: string; barcode: string | null; unit: string | null; description: string;
  quantity: number; location: string; bin: string | null; picked: number };
type List = { id: string; number: string; status: string; customer: string | null; source_ref: string; lines: Line[] };
type Check = { outcome: 'match' | 'wrong_item' | 'over_quantity' | 'unknown_code'; ok: boolean; why: string };

export default function PickMobile() {
  return <AppShell><PickMobileApp /></AppShell>;
}

function PickMobileApp() {
  const router = useRouter();
  if (!router.isReady) return null;
  const list = queryId(router.query.list) || '';
  return list ? <Picker id={list} /> : <ChooseList />;
}

function ChooseList() {
  const { data, error, reload } = useProcure<any>('pick_overview');
  const lists: any[] = (data?.lists || []).filter((row: any) => row.status === 'open' || row.status === 'picked');
  return (
    <div className="stack">
      <PageHead title="Pick on a phone" line="Choose a pick list, then scan each item as you take it off the shelf." />
      <ErrorNotice title="Could not load pick lists" message={error} onRetry={reload} />
      {!data ? <SkeletonTable rows={4} /> : lists.length === 0 ? (
        <div className="card"><EmptyState compact tone="done" icon="inventory" title="Nothing to pick" line="Every pick list is picked. Make new ones on Pick, pack and ship." /></div>
      ) : (
        <div className="stack">
          {lists.map((row) => (
            <Link key={row.id} href={`/dashboard/inventory/pick-mobile?list=${row.id}`} className="card" style={{ display: 'block', padding: 16 }}>
              <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, alignItems: 'center' }}>
                <strong style={{ fontSize: 18 }}>{row.number}</strong>
                <PickPill status={row.status} />
              </div>
              <div className="muted">{row.customer || 'No customer'} · {row.source_ref}</div>
            </Link>
          ))}
        </div>
      )}
      <p className="muted small"><Link href="/dashboard/inventory/shipping">Back to Pick, pack and ship</Link></p>
    </div>
  );
}

// The same walk as the wave pick: locations (main first), then each bin in its walk position. Unknown bins go last.
const walkPosition = (walk: any[], location: string, bin: string | null) => {
  const place = walk.findIndex((l) => l.name === location);
  const at = place < 0 || !bin ? -1 : walk[place].bins.findIndex((b: any) => b.code === bin);
  return [place < 0 ? 9999 : place, at < 0 ? 9999 : at];
};
const walkOrder = (walk: any[]) => (a: Line, b: Line) => {
  const [pa, ba] = walkPosition(walk, a.location, a.bin);
  const [pb, bb] = walkPosition(walk, b.location, b.bin);
  return pa - pb || ba - bb || a.line_no - b.line_no;
};
const TONE: Record<Check['outcome'], string> = { match: 'var(--good, #1a7f37)', over_quantity: 'var(--warn, #9a6700)', wrong_item: 'var(--bad, #cf222e)', unknown_code: 'var(--bad, #cf222e)' };

function Picker({ id }: { id: string }) {
  const { data: walk } = useProcure<any[]>('walk_order');
  const router = useRouter();
  const [list, setList] = useState<List | null>(null);
  const [counts, setCounts] = useState<Record<string, number>>({});
  const [at, setAt] = useState(0);
  const [code, setCode] = useState('');
  const [last, setLast] = useState<Check | null>(null);
  const [camera, setCamera] = useState(false);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const input = useRef<HTMLInputElement>(null);

  const load = async () => {
    try {
      const data = await call<List>('pick_list', { p_id: id });
      setList(data);
      setCounts(Object.fromEntries(data.lines.map((line) => [line.id, line.picked])));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  // eslint-disable-next-line react-hooks/exhaustive-deps
  useEffect(() => { load(); }, [id]);

  const lines = useMemo(() => (list ? [...list.lines].sort(walkOrder(walk || [])) : []), [list, walk]);
  const line = lines[at];
  const left = lines.filter((row) => (counts[row.id] || 0) < row.quantity).length;
  const editable = list ? list.status === 'open' || list.status === 'picked' : false;

  useEffect(() => { input.current?.focus(); }, [at, list]);

  const setCount = (lineId: string, value: number, max: number) => setCounts((old) => ({ ...old, [lineId]: Math.max(0, Math.min(max, value)) }));

  const scan = async (raw: string) => {
    const value = raw.trim();
    if (!value || !line || !list) return;
    setCode('');
    try {
      const result = await call<Check>('wms8160_check_scan', { p_list: list.id, p_line: line.id, p_code: value, p_count_so_far: counts[line.id] || 0 });
      setLast(result);
      if (result.ok) {
        const next = (counts[line.id] || 0) + 1;
        setCount(line.id, next, line.quantity);
        if (next >= line.quantity && at < lines.length - 1) setAt(at + 1);
      } else if (typeof navigator !== 'undefined' && navigator.vibrate) {
        navigator.vibrate(300);
      }
    } catch (err: any) {
      setLast({ outcome: 'unknown_code', ok: false, why: err.message });
    }
  };

  const submit = (event: FormEvent) => { event.preventDefault(); scan(code); };

  const save = () => run(async () => {
    if (!list) return;
    try {
      await call('save_picks', { p_id: list.id, p_lines: lines.map((row) => ({ id: row.id, picked: counts[row.id] || 0, picked_location_id: '' })) });
      toast.success(left === 0 ? `${list.number} picked` : `${list.number} saved`, { detail: left === 0 ? 'Ready to pack.' : `${left} ${left === 1 ? 'line' : 'lines'} still short.` });
      if (left === 0) router.push('/dashboard/inventory/pick-mobile');
      else load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  if (!list) return (
    <div className="stack">
      <PageHead title="Pick on a phone" line="Loading the pick list." />
      <ErrorNotice title="Could not load this pick list" message={error} onRetry={load} />
      {!error && <SkeletonTable rows={3} />}
    </div>
  );

  return (
    <div className="stack" style={{ maxWidth: 560 }}>
      <PageHead title={`Pick ${list.number}`} line={`${list.customer || 'No customer'} · ${lines.length - left} of ${lines.length} lines done`} />
      <ErrorNotice title="That didn’t work" message={error} />
      {!editable && <div className="card"><EmptyState compact icon="inventory" title={`This list is ${list.status}`} line="Only lists still being picked can be changed here." /></div>}

      {editable && line && (
        <div className="card stack" style={{ padding: 16 }}>
          <div className="muted small">Line {at + 1} of {lines.length}</div>
          <div style={{ fontSize: 28, fontWeight: 700 }}>{line.bin ? `Bin ${line.bin}` : 'No bin set'}</div>
          <div className="muted">{line.location}</div>
          <div style={{ fontSize: 20 }}>{line.description}</div>
          <div className="muted small">SKU {line.sku}{line.barcode ? ` · Barcode ${line.barcode}` : ''}</div>
          <div style={{ fontSize: 40, fontWeight: 700, textAlign: 'center' }} aria-live="polite">
            {counts[line.id] || 0} <span className="muted" style={{ fontSize: 24 }}>of {line.quantity}{line.unit ? ` ${line.unit}` : ''}</span>
          </div>

          <form onSubmit={submit} style={{ display: 'flex', gap: 8 }}>
            <input ref={input} aria-label="Scan or type a code" placeholder="Scan or type a code" value={code} autoComplete="off"
              onChange={(e) => setCode(e.target.value)} style={{ flex: 1, fontSize: 18, minHeight: 48 }} />
            <button type="submit" className="primary" disabled={!code.trim()} style={{ minHeight: 48 }}>Check</button>
          </form>
          <button type="button" onClick={() => setCamera(true)} style={{ minHeight: 48 }}>Scan with camera</button>
          {last && <p role="status" style={{ color: TONE[last.outcome], fontWeight: 600, margin: 0 }}>{last.why}</p>}

          <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: 8 }}>
            <button type="button" style={{ minHeight: 48 }} onClick={() => setCount(line.id, (counts[line.id] || 0) - 1, line.quantity)}>Take one off</button>
            <button type="button" style={{ minHeight: 48 }} onClick={() => setCount(line.id, (counts[line.id] || 0) + 1, line.quantity)}>Add one by hand</button>
            <button type="button" style={{ minHeight: 48 }} disabled={at === 0} onClick={() => { setAt(at - 1); setLast(null); }}>Previous line</button>
            <button type="button" style={{ minHeight: 48 }} disabled={at >= lines.length - 1} onClick={() => { setAt(at + 1); setLast(null); }}>
              {(counts[line.id] || 0) < line.quantity ? 'Skip, come back later' : 'Next line'}
            </button>
          </div>
          <p className="muted small" style={{ margin: 0 }}>Adding by hand is not checked, so scanning is safer.</p>
        </div>
      )}

      {editable && (
        <div className="card stack" style={{ padding: 16 }}>
          <h2 style={{ margin: 0 }}>All lines</h2>
          {lines.map((row, i) => (
            <button key={row.id} type="button" className="ghost" onClick={() => { setAt(i); setLast(null); }}
              style={{ display: 'flex', justifyContent: 'space-between', textAlign: 'left', minHeight: 44, fontWeight: i === at ? 700 : 400 }}>
              <span>{row.bin || '—'} · {row.description}</span>
              <span>{counts[row.id] || 0}/{row.quantity}</span>
            </button>
          ))}
          <button type="button" className="primary" disabled={busy} onClick={save} style={{ minHeight: 52 }}>
            {left === 0 ? 'Finish picking' : `Save, ${left} ${left === 1 ? 'line' : 'lines'} still short`}
          </button>
        </div>
      )}

      <p className="muted small"><Link href="/dashboard/inventory/pick-mobile">Choose another list</Link> · <Link href={`/dashboard/inventory/shipping/${list.id}`}>Open on the desk screen</Link></p>
      {camera && <CountCamera onCode={(value) => { setCamera(false); scan(value); }} onClose={() => setCamera(false)} />}
    </div>
  );
}
