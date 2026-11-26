import { FormEvent, useEffect, useMemo, useRef, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { ScanWithCamera } from '@/components/BarcodeScanner';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import SubscriptionsNav from '@/components/SubscriptionsNav';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { qrSvgPath } from '@/lib/qr';
import useSubmit from '@/lib/useSubmit';
import ErrorNotice from '@/components/ErrorNotice';
import Segmented from '@/components/ui/Segmented';
import s from '@/styles/subscriptions.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Door() {
  return <AppShell><DoorApp /></AppShell>;
}

const when = (iso?: string | null) => (iso ? new Date(iso).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' }) : 'Never');

function DoorApp() {
  const canEdit = !!useAccount()?.canEdit;
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [tablet, setTablet] = useState(false);
  const [search, setSearch] = useState('');
  const [show, setShow] = useState<'all' | 'blocked' | 'nocard'>('all');
  const [card, setCard] = useState<any>(null);

  const load = async () => {
    try {
      setData(await rpc('billing', 'door_overview'));
      setError('');
    } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const members = useMemo(() => (data?.members || []).filter((m: any) => (show === 'all' || (show === 'blocked' ? !m.door?.allowed : !m.code)) && (!search || `${m.name} ${m.email || ''}`.toLowerCase().includes(search.toLowerCase()))), [data, search, show]);

  if (tablet) return <DoorTablet onExit={() => { setTablet(false); load(); }} />;

  return (
    <div className="stack">
      <SubscriptionsNav />
      <div className="page-head">
        <div>
          <h1>Door check-in</h1>
          <p className="muted">Members scan their card or type a PIN on a tablet at the door. Only active or trial memberships with nothing overdue get in, and every visit is logged.</p>
        </div>
        {canEdit && <button className="primary" onClick={() => setTablet(true)}><Icon name="monitor" size={16} /> Open door screen</button>}
      </div>
      <ErrorNotice title="Door check-in didn’t load" message={error} onRetry={load} />
      {!data ? (error ? null : <><SkeletonStats count={3} /><SkeletonTable rows={6} columns={5} /></>) : (
        <>
          {Number(data.today_denied) > 0 && (
            <div className={`card ${s.attention}`} role="note" aria-label="Needs attention">
              <strong>Needs attention</strong>
              <ul><li><b>{data.today_denied}</b> turned away today. Overdue or expired members can be won back with a renewal. <button type="button" className="link" onClick={() => setShow('blocked')}>Show blocked members</button></li></ul>
            </div>
          )}
          <div className="stats">
            <div className="card"><span className="stat-label">In today</span><span className="stat-value">{data.today_in}</span><span className="muted">Different members checked in</span></div>
            <div className="card"><span className="stat-label">Turned away today</span><span className="stat-value">{data.today_denied}</span><span className="muted">Expired, paused, overdue or unknown</span></div>
            <div className="card"><span className="stat-label">Members</span><span className="stat-value">{data.members.length}</span><span className="muted">{data.members.filter((m: any) => m.door?.allowed).length} can come in now</span></div>
          </div>

          <div className="card stack">
            <div style={{ display: 'flex', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
              <h2 style={{ marginRight: 'auto' }}>Members</h2>
              <input type="search" aria-label="Search members" placeholder="Search members" value={search} onChange={(e) => setSearch(e.target.value)} style={{ maxWidth: 240, minHeight: 44 }} />
              <Segmented label="Show members" size="sm" value={show} onChange={setShow} options={[
                { value: 'all', label: `All ${data.members.length}` },
                { value: 'blocked', label: `Blocked ${data.members.filter((m: any) => !m.door?.allowed).length}` },
                { value: 'nocard', label: `No card ${data.members.filter((m: any) => !m.code).length}` }]} />
            </div>
            {data.members.length === 0 ? (
              <EmptyState icon="subscriptions" title="No members yet" line="Anyone with a subscription shows up here. Add a membership plan and a subscription first." action={{ label: 'Subscriptions', href: '/dashboard/subscriptions/list' }} />
            ) : (
              members.length === 0 ? <EmptyState compact icon="search" title="No members match" line="Try another search or show everyone." action={{ label: 'Clear filters', onClick: () => { setSearch(''); setShow('all'); } }} /> :
              <div className="table-wrap"><table className={s.collapse}>
                <thead><tr><th>Member</th><th>At the door</th><th className={s.lo}>Card</th><th className={s.lo}>Last visit</th><th /></tr></thead>
                <tbody>
                  {members.map((m: any) => (
                    <tr key={m.customer_id}>
                      <td>{m.name}<div className="muted">{m.door?.plan || m.email || ''}</div></td>
                      <td><span className={`badge ${m.door?.allowed ? 'active' : 'overdue'}`}>{m.door?.allowed ? 'Can come in' : 'Blocked'}</span> <span className="muted">{m.door?.reason}</span></td>
                      <td className={s.lo}>{m.code ? <>{m.pass_active ? 'Card' : 'Card off'}{m.has_pin ? ' + PIN' : ''}</> : <span className="muted">None yet</span>}</td>
                      <td className={s.lo}>{when(m.last_visit)}</td>
                      <td style={{ textAlign: 'right' }}>{canEdit && <button className="small" onClick={() => setCard(m)}>{m.code ? 'Card and PIN' : 'Issue card'}</button>}</td>
                    </tr>
                  ))}
                </tbody>
              </table></div>
            )}
          </div>

          <div className="card stack">
            <h2>Visit log</h2>
            <div className="table-wrap"><table>
              <thead><tr><th>When</th><th>Member</th><th>How</th><th>Result</th></tr></thead>
              <tbody>
                {data.visits.map((v: any, i: number) => (
                  <tr key={i}>
                    <td>{when(v.at)}</td><td>{v.name || <span className="muted">Unknown</span>}</td>
                    <td>{v.method === 'qr' ? 'Card' : v.method === 'pin' ? 'PIN' : 'Desk'}</td>
                    <td><span className={`badge ${v.allowed ? 'active' : 'overdue'}`}>{v.allowed ? 'Let in' : 'Turned away'}</span> <span className="muted">{v.allowed ? '' : v.reason}</span></td>
                  </tr>
                ))}
                {data.visits.length === 0 && <tr><td colSpan={4} className="muted">No visits yet.</td></tr>}
              </tbody>
            </table></div>
          </div>
        </>
      )}
      {card && <CardForm member={card} onClose={() => setCard(null)} onSaved={() => { setCard(null); load(); }} />}
    </div>
  );
}

function CardForm({ member, onClose, onSaved }: { member: any; onClose: () => void; onSaved: () => void }) {
  const { busy, run } = useSubmit();
  const [pass, setPass] = useState<any>(member.code ? { code: member.code, has_pin: member.has_pin, is_active: member.pass_active } : null);
  const [pin, setPin] = useState('');
  const [error, setError] = useState('');
  const qr = useMemo(() => { try { return pass?.code ? qrSvgPath(`GETLY:${pass.code}`) : null; } catch { return null; } }, [pass?.code]);

  const save = (args: Record<string, unknown>, done: string) => run(async () => {
    try {
      const out = await rpc('billing', 'door_issue_pass', { p_customer: member.customer_id, ...args });
      setPass(out);
      setPin('');
      setError('');
      toast.success(done);
    } catch (err: any) { setError(err.message); }
  });

  const submitPin = (e: FormEvent) => { e.preventDefault(); save({ p_pin: pin }, 'PIN set'); };

  return (
    <Modal title={`${member.name}: door card`} onClose={pass ? onSaved : onClose}>
      <div className="stack">
        {!pass ? (
          <>
            <p>Make a card with a QR code the door tablet can scan. You can print it or the member can show it on their phone.</p>
            <div className="form-actions"><button className="primary" disabled={busy} onClick={() => save({}, 'Card issued')}>Issue card</button><button type="button" onClick={onClose}>Cancel</button></div>
          </>
        ) : (
          <>
            <div id="door-card" style={{ border: '1px solid var(--border)', borderRadius: 12, padding: 16, display: 'grid', justifyItems: 'center', gap: 8, background: '#fff', color: '#000' }}>
              <strong>{member.name}</strong>
              {qr && <svg width={180} height={180} viewBox={`0 0 ${qr.size} ${qr.size}`} role="img" aria-label="Member QR code" shapeRendering="crispEdges"><path d={qr.path} fill="#000" /></svg>}
              <code style={{ letterSpacing: 2 }}>{pass.code}</code>
            </div>
            {!pass.is_active && <p className="error">This card is switched off.</p>}
            <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
              <button onClick={() => printCard(member.name)}>Print card</button>
              <button disabled={busy} onClick={async () => (await confirmDialog('Make a new code? The old card stops working.')) && save({ p_new_code: true }, 'New card made')}>Replace lost card</button>
              <button disabled={busy} onClick={() => save({ p_active: !pass.is_active }, pass.is_active ? 'Card switched off' : 'Card switched on')}>{pass.is_active ? 'Switch card off' : 'Switch card on'}</button>
            </div>
            <form onSubmit={submitPin} className="form-grid" style={{ alignItems: 'end' }}>
              <label>{pass.has_pin ? 'Change PIN' : 'PIN for the keypad'}<input inputMode="numeric" pattern="\d{4,8}" required maxLength={8} value={pin} onChange={(e) => setPin(e.target.value.replace(/\D/g, ''))} placeholder="4 to 8 digits" autoComplete="off" /></label>
              <button disabled={busy}>Save PIN</button>
            </form>
            <p className="muted" style={{ fontSize: 13 }}>PINs are stored scrambled. Each member needs a different one.</p>
          </>
        )}
        {error && <p className="error">{error}</p>}
      </div>
    </Modal>
  );
}

const printCard = (name: string) => {
  const card = document.getElementById('door-card');
  if (!card) return;
  const win = window.open('', '_blank', 'width=420,height=520');
  if (!win) return;
  win.document.write(`<!doctype html><title>${name.replace(/[<>&]/g, '')}</title><style>body{font-family:system-ui;display:grid;place-items:center;margin:0;padding:24px}@page{size:85.6mm 54mm;margin:0}</style>${card.outerHTML}<script>window.onload=()=>{window.print();}</script>`);
  win.document.close();
};

// Full-screen page for a tablet by the door. A USB/Bluetooth scanner types the code into the box;
// the camera button uses the browser's own QR reader. The result shows big, then clears.
function DoorTablet({ onExit }: { onExit: () => void }) {
  const { busy, run } = useSubmit();
  const [code, setCode] = useState('');
  const [pin, setPin] = useState('');
  const [result, setResult] = useState<any>(null);
  const input = useRef<HTMLInputElement>(null);
  const timer = useRef<ReturnType<typeof setTimeout>>(undefined);

  useEffect(() => { input.current?.focus(); return () => clearTimeout(timer.current); }, []);

  const check = (args: Record<string, unknown>) => run(async () => {
    clearTimeout(timer.current);
    try {
      setResult(await rpc('billing', 'door_check_in', args));
    } catch (err: any) {
      setResult({ allowed: false, reason: err.message });
    }
    setCode('');
    setPin('');
    timer.current = setTimeout(() => { setResult(null); input.current?.focus(); }, 4000);
  });

  const submitCode = (e: FormEvent) => { e.preventDefault(); if (code.trim()) check({ p_code: code.trim() }); };
  const press = (key: string) => {
    if (key === 'clear') return setPin('');
    if (key === 'go') return pin.length >= 4 && check({ p_pin: pin });
    if (pin.length < 8) setPin(pin + key);
  };

  return (
    <div style={{ position: 'fixed', inset: 0, zIndex: 1000, background: result ? (result.allowed ? '#0f7b3f' : '#b42318') : 'var(--bg, #fff)', color: result ? '#fff' : 'var(--text)', display: 'grid', placeItems: 'center', padding: 16, transition: 'background .2s' }}>
      <button type="button" onClick={onExit} style={{ position: 'absolute', top: 12, right: 12 }} className="small">Close door screen</button>
      {result ? (
        <div style={{ textAlign: 'center', display: 'grid', gap: 12 }} role="status" aria-live="assertive">
          <div style={{ fontSize: 'clamp(40px, 10vw, 96px)', fontWeight: 800 }}>{result.allowed ? 'Welcome' : 'Please see the desk'}</div>
          {result.name && <div style={{ fontSize: 'clamp(24px, 5vw, 48px)', fontWeight: 600 }}>{result.name}</div>}
          <div style={{ fontSize: 22 }}>{result.reason}</div>
          {result.allowed && result.visits_30d !== undefined && <div style={{ fontSize: 18, opacity: 0.85 }}>Visit {Number(result.visits_30d)} in the last 30 days</div>}
        </div>
      ) : (
        <div style={{ display: 'grid', gap: 24, width: 'min(420px, 100%)', textAlign: 'center' }}>
          <h1 style={{ fontSize: 34 }}>Scan your card</h1>
          <form onSubmit={submitCode} style={{ display: 'flex', gap: 8 }}>
            <input ref={input} value={code} onChange={(e) => setCode(e.target.value)} placeholder="Scan or type the card code" aria-label="Card code" autoComplete="off" style={{ fontSize: 20, flex: 1 }} />
            <ScanWithCamera onCode={(c) => check({ p_code: c })} label="Camera" />
          </form>
          <div className="muted">or type your PIN</div>
          <div aria-label="PIN" style={{ fontSize: 32, letterSpacing: 12, minHeight: 44 }}>{'•'.repeat(pin.length)}</div>
          <div style={{ display: 'grid', gridTemplateColumns: 'repeat(3, 1fr)', gap: 10 }}>
            {['1', '2', '3', '4', '5', '6', '7', '8', '9', 'clear', '0', 'go'].map((k) => (
              <button key={k} type="button" disabled={busy} onClick={() => press(k)} className={k === 'go' ? 'primary' : ''} style={{ fontSize: 26, padding: '18px 0' }}>
                {k === 'clear' ? 'Clear' : k === 'go' ? 'Enter' : k}
              </button>
            ))}
          </div>
        </div>
      )}
    </div>
  );
}
