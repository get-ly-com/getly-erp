import { useCallback, useEffect, useState } from 'react';
import Link from 'next/link';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ExitReady from '@/components/ExitReady';
import ErrorNotice from '@/components/ErrorNotice';
import LenderPackView from '@/components/LenderPackView';
import VatProof from '@/components/VatProof';
import { toast } from '@/components/Toast';
import { rows, rpc } from '@/lib/db';
import { lenderWorkbook, type Checks } from '@/lib/lenderPack';
import { downloadXlsx } from '@/lib/xlsxWrite';
import { confirmDialog } from '@/components/ConfirmDialog';

// Lender pack: one click turns the books into what a bank asks for with a loan or credit-line
// application. Built and checked in the database (accounting.lender_pack_create, migration 1060);
// downloads as PDF (print) and Excel; a read-only link that expires can be shared once no data
// check blocks it, and every open is logged.

export default function LenderPackPage() {
  return <AppShell><LenderPacks /></AppShell>;
}

type Pack = {
  id: string; as_of: string; months: number; purpose: string | null; created_at: string; ready: boolean;
  share_token: string | null; share_expires: string | null; share_note: string | null; data: any; checks: Checks;
};
type Access = { id: string; pack_id: string; event: string; detail: string | null; at: string };

const lastMonthEnd = () => { const d = new Date(); d.setDate(0); return d.toISOString().slice(0, 10); };
const EVENT: Record<string, string> = { built: 'Built', shared: 'Link shared', revoked: 'Link turned off', viewed: 'Opened by lender', expired_attempt: 'Expired link tried' };

function LenderPacks() {
  const [asOf, setAsOf] = useState(lastMonthEnd());
  const [months, setMonths] = useState(24);
  const [purpose, setPurpose] = useState('');
  const [packs, setPacks] = useState<Pack[]>([]);
  const [open, setOpen] = useState<Pack | null>(null);
  const [log, setLog] = useState<Access[]>([]);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [days, setDays] = useState(14);
  const [note, setNote] = useState('');

  const load = useCallback(async (select?: string) => {
    try {
      const list = await rows<Pack>('accounting', 'lender_packs', (q) => q.order('created_at', { ascending: false }).limit(20));
      setPacks(list); setError('');
      setOpen((o) => list.find((p) => p.id === (select || o?.id)) || list[0] || null);
    } catch (e: any) { setError(e.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  useEffect(() => {
    if (!open) { setLog([]); return; }
    rows<Access>('accounting', 'lender_pack_access', (q) => q.eq('pack_id', open.id).order('at', { ascending: false }).limit(50))
      .then(setLog).catch(() => setLog([]));
  }, [open]);

  const build = async () => {
    setBusy(true);
    try {
      const id = await rpc<string>('accounting', 'lender_pack_create', { p_as_of: asOf, p_months: months, p_purpose: purpose || null });
      toast.success('Lender pack built');
      await load(String(id));
    } catch (e: any) { toast.error(e.message); }
    setBusy(false);
  };

  const share = async (on: boolean) => {
    if (!open) return;
    try {
      const r = await rpc<{ token: string | null; expires: string | null }>('accounting', 'lender_pack_share', { p_pack: open.id, p_days: on ? days : 0, p_note: on ? note || null : null });
      if (r.token) {
        await navigator.clipboard?.writeText(`${window.location.origin}/lender/${r.token}`).catch(() => undefined);
        toast.success(`Link copied. It works until ${new Date(String(r.expires)).toLocaleDateString()}.`);
      } else toast.success('Link turned off. Anyone using it has lost access.');
      await load(open.id);
    } catch (e: any) { toast.error(e.message); }
  };

  const excel = () => {
    if (!open) return;
    const name = `${String(open.data?.company || 'Company').replace(/[^\w -]+/g, '').trim()} lender pack ${open.as_of}`;
    downloadXlsx(name, lenderWorkbook(open.data, open.checks));
  };

  const live = open?.share_token && open.share_expires && new Date(open.share_expires) > new Date();
  const blocks = open?.checks?.items?.filter((c) => c.status === 'block') || [];
  const warns = open?.checks?.items?.filter((c) => c.status === 'warn') || [];

  return (
    <div className="stack">
      <div className="no-print"><AccountingNav /></div>
      <PageHead className="no-print" title="Lender pack"
        line="Everything a bank asks for with a loan or credit-line application, from your books in one click: accounts for up to 3 years, cash flow, ageing, bank activity, loans, tax status, payroll and the ratios lenders test." />
      {error && <ErrorNotice title="Lender packs didn’t load" message={error} onRetry={() => load()} />}

      <ExitReady />

      <div className="card no-print">
        <div className="report-filters">
          <label>Up to<input type="date" value={asOf} onChange={(e) => setAsOf(e.target.value)} /></label>
          <label>Period<select value={months} onChange={(e) => setMonths(Number(e.target.value))}>
            <option value={12}>12 months</option><option value={24}>24 months</option><option value={36}>36 months</option>
          </select></label>
          <label style={{ flex: 1, minWidth: 200 }}>For (optional)<input value={purpose} maxLength={200} placeholder="e.g. Working-capital line, Bank Alfalah" onChange={(e) => setPurpose(e.target.value)} /></label>
          <button className="primary" disabled={busy} onClick={build}>{busy ? 'Building…' : 'Build lender pack'}</button>
        </div>
        <p className="muted small" style={{ marginTop: 8 }}>Most banks ask for 2 to 3 years of accounts and 6 to 12 months of bank activity. Use the last full month so no month is part-way through.</p>
      </div>

      {packs.length > 0 && open && (
        <div className="card no-print stack">
          <div className="report-filters">
            <label>Saved pack
              <select value={open.id} onChange={(e) => setOpen(packs.find((p) => p.id === e.target.value) || null)}>
                {packs.map((p) => <option key={p.id} value={p.id}>{p.as_of} · {p.months} months{p.purpose ? ` · ${p.purpose}` : ''} · built {new Date(p.created_at).toLocaleString()}</option>)}
              </select>
            </label>
            <button onClick={() => window.print()}>Download PDF</button>
            <button onClick={excel}>Download Excel</button>
          </div>

          {blocks.length > 0 ? (
            <div>
              <h3 style={{ margin: '4px 0' }}>Fix {blocks.length === 1 ? 'this' : `these ${blocks.length}`} before sharing</h3>
              <ul style={{ margin: 0, paddingLeft: 18 }}>
                {blocks.map((c) => <li key={c.key} style={{ marginBottom: 6 }}><b>{c.finding}</b> {c.fix} <Link href={c.link}>Open</Link>
                  {Array.isArray(c.examples) && c.examples.length > 0 && <div className="muted small">{c.examples.slice(0, 5).map((x: any) => (typeof x === 'string' ? x : [x.ref, x.who, x.description, x.account, x.item, x.date, x.amount].filter((v) => v !== undefined && v !== null).join(' · '))).join('; ')}</div>}
                </li>)}
              </ul>
              <p className="muted small">The PDF and Excel still download, marked draft. Build the pack again once these are fixed to share it.</p>
            </div>
          ) : (
            <div className="stack" style={{ gap: 8 }}>
              <h3 style={{ margin: '4px 0' }}>Share with a lender</h3>
              <div className="report-filters">
                <label>Link works for<select value={days} onChange={(e) => setDays(Number(e.target.value))}>
                  {[3, 7, 14, 30].map((n) => <option key={n} value={n}>{n} days</option>)}
                </select></label>
                <label style={{ flex: 1, minWidth: 200 }}>Who it is for (shown in the log)<input value={note} maxLength={200} placeholder="e.g. Relationship manager, HBL" onChange={(e) => setNote(e.target.value)} /></label>
                <button className="primary" onClick={() => share(true)}>{live ? 'New link' : 'Create link'}</button>
                {live && <button className="danger" onClick={async () => { if ((await confirmDialog('Turn off the link? Anyone using it loses access at once.'))) share(false); }}>Turn off link</button>}
              </div>
              {live && <p className="muted small" style={{ wordBreak: 'break-all' }}>Live: {typeof window !== 'undefined' ? window.location.origin : ''}/lender/{open.share_token} · until {new Date(String(open.share_expires)).toLocaleString()}. Read-only, no account needed.</p>}
              {warns.length > 0 && <p className="muted small">{warns.length} point{warns.length === 1 ? '' : 's'} to review (not blocking): {warns.map((w) => w.title).join('; ')}.</p>}
            </div>
          )}

          {log.length > 0 && (
            <details>
              <summary>Access log ({log.length})</summary>
              <table style={{ marginTop: 8 }}><tbody>{log.map((l) => <tr key={l.id}><td style={{ whiteSpace: 'nowrap' }}>{new Date(l.at).toLocaleString()}</td><td>{EVENT[l.event] || l.event}</td><td className="muted small">{l.detail || ''}</td></tr>)}</tbody></table>
            </details>
          )}
        </div>
      )}

      {open && <VatProof months={Number(open.months) >= 24 ? 24 : 12} />}
      {open ? <LenderPackView data={open.data} checks={open.checks} purpose={open.purpose} />
        : !error && <div className="card"><EmptyState icon="accounting" title="No lender pack yet"
            line="Pick the last full month and how many years, then build. ErpJoy checks the books first and tells you exactly what to fix before a lender sees them."
            action={{ label: busy ? 'Building…' : 'Build lender pack', onClick: build }} /></div>}
    </div>
  );
}
