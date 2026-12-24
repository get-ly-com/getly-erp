import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { TRIAL_DAYS, byChannel, type Channel } from '@/lib/moduleTrial';

// Platform admin: companies asking to upgrade, and their prices (migration 6828). Setting a price
// shows "Your price: X a month" on the company's Plan & billing page, where they pay by card.
// Changing the price of a company already paying applies from its next monthly payment.

type Row = {
  tenant_id: string; company: string; owner_email: string | null; plan: string;
  status: 'requested' | 'quoted' | 'active' | 'past_due' | 'cancelled';
  note: string | null; requested_at: string | null;
  amount_cents: number | null; currency: string | null; quoted_at: string | null; quote_note: string | null;
  card_last4: string | null; paid_through: string | null; last_error: string | null;
};

const LABEL: Record<Row['status'], [string, string]> = {
  requested: ['Needs a price', 'pending'],
  quoted: ['Price sent', 'pending'],
  active: ['Paying', 'approved'],
  past_due: ['Payment failed', 'rejected'],
  cancelled: ['Cancelled', 'rejected']
};

const money = (cents: number | null, currency: string | null) =>
  cents && currency ? `${(cents / 100).toFixed(2)} ${currency.toUpperCase()}` : '';

export default function PlatformUpgrades() {
  const [rows, setRows] = useState<Row[] | null>(null);
  const load = useCallback(() => rpc<Row[]>('public', 'platform_upgrade_requests', {}, false)
    .then(setRows).catch((e) => toast.error(e.message)), []);
  useEffect(() => { load(); }, [load]);

  return <div className="stack"><TrialRequests /><Prices rows={rows} onSaved={setRows} /></div>;
}

type Ask = {
  tenant_id: string; company: string; modules: { key: string; name: string }[];
  channel: Channel; phone: string | null; email: string | null; requested_at: string; lead_id: string | null;
};

// Free companies asking to try more modules (migration 8780). The same request is a lead with a task in ErpJoy's CRM.
function TrialRequests() {
  const hasCompany = !!useAccount();   // leads open inside a company; some of our staff have none
  const [asks, setAsks] = useState<Ask[] | null>(null);
  const [busy, setBusy] = useState('');
  useEffect(() => { rpc<Ask[]>('public', 'platform_module_requests', {}, false).then(setAsks).catch((e) => { setAsks([]); toast.error(e.message); }); }, []);
  if (!asks?.length) return null;

  const give = async (ask: Ask) => {
    setBusy(ask.tenant_id);
    try {
      setAsks(await rpc<Ask[]>('public', 'platform_give_trial', { p_tenant: ask.tenant_id, p_modules: ask.modules.map((m) => m.key), p_days: TRIAL_DAYS }, false));
      toast.success(`${ask.company} can use ${ask.modules.map((m) => m.name).join(', ')} for ${TRIAL_DAYS} days`);
    } catch (e: any) { toast.error(e.message); }
    setBusy('');
  };

  return (
    <section className="card">
      <h2>Asking for a trial</h2>
      <ul style={{ listStyle: 'none', margin: 0, padding: 0 }}>
        {asks.map((a) => (
          <li key={a.tenant_id} style={{ display: 'flex', gap: 12, flexWrap: 'wrap', alignItems: 'center', padding: '8px 0' }}>
            <span style={{ flex: 1, minWidth: 220 }}>
              <strong>{a.company}</strong> wants {a.modules.map((m) => m.name).join(', ')}<br />
              <span className="muted">Contact {byChannel(a.channel)}: {a.channel === 'email' ? a.email : a.phone} · asked {formatDate(a.requested_at)}</span>
            </span>
            {a.lead_id && hasCompany && <Link className="button small ghost" href={`/dashboard/crm/lead/${a.lead_id}`}>Open lead</Link>}
            <button type="button" className="button small primary" disabled={!!busy} onClick={() => give(a)}>{busy === a.tenant_id ? 'Giving…' : `Give ${TRIAL_DAYS} days`}</button>
          </li>
        ))}
      </ul>
    </section>
  );
}

function Prices({ rows, onSaved }: { rows: Row[] | null; onSaved: (rows: Row[]) => void }) {
  if (!rows) return <div className="card"><Skeleton width="100%" height={140} /></div>;
  if (!rows.length) {
    return <div className="card"><EmptyState compact icon="paid" title="No upgrade requests yet" line="When a company asks for its price on Plan & billing, it shows up here." /></div>;
  }
  return (
    <div className="stack">
      {rows.map((r) => <UpgradeRow key={r.tenant_id} row={r} onSaved={onSaved} />)}
    </div>
  );
}

function UpgradeRow({ row, onSaved }: { row: Row; onSaved: (rows: Row[]) => void }) {
  const [amount, setAmount] = useState(row.amount_cents ? (row.amount_cents / 100).toFixed(2) : '');
  const [currency, setCurrency] = useState((row.currency || 'usd').toUpperCase());
  const [note, setNote] = useState(row.quote_note || '');
  const [busy, setBusy] = useState(false);
  const [label, tone] = LABEL[row.status];

  const save = async () => {
    const cents = Math.round(Number(amount) * 100);
    if (!Number.isFinite(cents) || cents < 100) { toast.error('Enter a monthly price of at least 1.00'); return; }
    setBusy(true);
    try {
      onSaved(await rpc<Row[]>('public', 'platform_set_quote', {
        p_tenant: row.tenant_id, p_amount_cents: cents, p_currency: currency.trim(), p_note: note.trim() || null
      }, false));
      toast.success(`Price set for ${row.company}`, { detail: 'They see it on their Plan & billing page.' });
    } catch (e: any) { toast.error(e.message); }
    setBusy(false);
  };

  return (
    <section className="card">
      <h2>{row.company} <span className={`badge ${tone}`}>{label}</span>
        <span className="muted"> · {row.plan} plan{row.owner_email ? ` · ${row.owner_email}` : ''}</span></h2>
      {row.requested_at && <p className="muted">Asked {formatDate(row.requested_at)}{row.note ? `: “${row.note}”` : ''}</p>}
      {(row.status === 'active' || row.status === 'past_due') && (
        <p className="muted">{money(row.amount_cents, row.currency)} a month · card ending {row.card_last4 || '????'} · paid until {formatDate(row.paid_through)}</p>
      )}
      {row.last_error && <p className="muted">Last payment error: {row.last_error}</p>}
      <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'flex-end' }}>
        <label>Monthly price<input inputMode="decimal" value={amount} onChange={(e) => setAmount(e.target.value)} placeholder="49.00" style={{ width: 110 }} /></label>
        <label>Currency<input value={currency} maxLength={3} onChange={(e) => setCurrency(e.target.value.toUpperCase())} style={{ width: 70 }} /></label>
        <label style={{ flex: 1, minWidth: 200 }}>Note to the company (optional)<input value={note} maxLength={300} onChange={(e) => setNote(e.target.value)} placeholder="Includes 10 people, all modules, UAE + KSA" /></label>
        <button type="button" className="primary" disabled={busy} onClick={save}>{row.amount_cents ? 'Update price' : 'Send price'}</button>
      </div>
    </section>
  );
}
