import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AccountingNav from '@/components/AccountingNav';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';

// Auto-Chase Ladder (migration 5300): overdue invoices get a polite reminder on each ladder day by email,
// SMS or WhatsApp through the messaging hub, with the pay-all link. Paid, disputed or promised invoices stop on their own.

export default function AutoChase() {
  return <AppShell><AutoChaseApp /></AppShell>;
}

type Settings = { enabled: boolean; steps: number[]; use_email: boolean; use_sms: boolean; use_whatsapp: boolean; wa_template: string | null; min_amount: number };
type Row = { at: string; channel: string; to: string | null; status: string; error: string | null; invoice_id: string };
type Data = {
  settings: Settings; currency: string; online_payments: boolean;
  overdue: { count: number; amount: number }; due_today: number;
  sent: { count: number; skipped: number; failed: number }; collected_after: number; recent: Row[];
};

const fmt = (v: number, c: string) => {
  try { return new Intl.NumberFormat('en-US', { style: 'currency', currency: c, maximumFractionDigits: 0 }).format(Number(v) || 0); }
  catch { return `${c} ${Math.round(Number(v) || 0).toLocaleString()}`; }
};
const MAX_STEPS = 8;

function AutoChaseApp() {
  const account = useAccount();
  const canEdit = account?.isManager !== false;
  const [data, setData] = useState<Data | null>(null);
  const [draft, setDraft] = useState<Settings | null>(null);
  const [stepsText, setStepsText] = useState('');
  const [error, setError] = useState('');
  const [saving, setSaving] = useState(false);

  const load = useCallback(async () => {
    try {
      const d = await rpc<Data>('accounting', 'autochase_overview');
      setData(d); setDraft(d.settings); setStepsText(d.settings.steps.join(', ')); setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const head = <PageHead title="Auto-chase" line="Overdue invoices get a polite reminder on each day you choose, by email, SMS or WhatsApp, with a link to pay. It stops by itself when the invoice is paid, disputed or the customer promises a date." />;

  if (error && !data) return <div className="stack"><AccountingNav />{head}<ErrorNotice title="Auto-chase didn’t load" message={error} onRetry={load} /></div>;
  if (!data || !draft) return <div className="stack"><AccountingNav />{head}<SkeletonStats count={4} /><SkeletonTable rows={5} columns={4} /></div>;

  const save = async (enabled = draft.enabled) => {
    const steps = stepsText.split(/[\s,]+/).filter(Boolean).map(Number);
    if (!steps.length || steps.some((s) => !Number.isInteger(s) || s < 0 || s > 365) || steps.length > MAX_STEPS) {
      setError(`Enter 1 to ${MAX_STEPS} whole days between 0 and 365, for example 1, 7, 14, 30.`); return;
    }
    setSaving(true);
    try {
      const d = await rpc<Data>('accounting', 'autochase_save', {
        p_enabled: enabled, p_steps: steps, p_use_email: draft.use_email, p_use_sms: draft.use_sms,
        p_use_whatsapp: draft.use_whatsapp, p_wa_template: draft.wa_template, p_min_amount: Number(draft.min_amount) || 0
      });
      setData(d); setDraft(d.settings); setStepsText(d.settings.steps.join(', ')); setError('');
      toast.success(enabled ? 'Auto-chase is on' : 'Auto-chase saved', { detail: enabled ? 'Reminders go out every morning at 06:00 UTC.' : undefined });
    } catch (err: any) { setError(err.message); }
    finally { setSaving(false); }
  };

  const c = data.currency;
  return (
    <div className="stack">
      <AccountingNav />
      {head}
      {error && <p className="notice" role="alert">{error}</p>}

      <div className="stats">
        <div className="card"><span className="muted">Overdue now</span><strong>{fmt(data.overdue.amount, c)}</strong><span className="muted">{data.overdue.count} invoices</span></div>
        <div className="card"><span className="muted">Reminders due today</span><strong>{data.due_today}</strong><span className="muted">{draft.enabled ? 'sent at 06:00 UTC' : 'turn on to send'}</span></div>
        <div className="card"><span className="muted">Sent, last 30 days</span><strong>{data.sent.count}</strong><span className="muted">{data.sent.skipped} skipped, {data.sent.failed} failed</span></div>
        <div className="card"><span className="muted">Paid after a reminder</span><strong>{fmt(data.collected_after, c)}</strong><span className="muted">last 90 days</span></div>
      </div>

      <section className="card stack" aria-label="Settings">
        <div className="row" style={{ justifyContent: 'space-between' }}>
          <strong>{draft.enabled ? 'On: reminders are being sent' : 'Off: nothing is sent'}</strong>
          {canEdit && <button type="button" className={draft.enabled ? 'ghost' : 'primary'} disabled={saving} onClick={() => save(!draft.enabled)}>
            {draft.enabled ? 'Turn off' : 'Turn on'}</button>}
        </div>
        <label>Days after the due date to send a reminder
          <input value={stepsText} disabled={!canEdit} onChange={(e) => setStepsText(e.target.value)} placeholder="1, 7, 14, 30" />
          <span className="muted">The first is friendly, the middle ones firmer, the last says you will call.</span>
        </label>
        <fieldset className="row" disabled={!canEdit}>
          <legend>Send by</legend>
          <label><input type="checkbox" checked={draft.use_email} onChange={(e) => setDraft({ ...draft, use_email: e.target.checked })} /> Email</label>
          <label><input type="checkbox" checked={draft.use_sms} onChange={(e) => setDraft({ ...draft, use_sms: e.target.checked })} /> SMS</label>
          <label><input type="checkbox" checked={draft.use_whatsapp} onChange={(e) => setDraft({ ...draft, use_whatsapp: e.target.checked })} /> WhatsApp</label>
        </fieldset>
        {draft.use_whatsapp && (
          <label>WhatsApp template id (an approved template with 5 placeholders: name, invoice, amount, days, pay link)
            <input value={draft.wa_template || ''} disabled={!canEdit} onChange={(e) => setDraft({ ...draft, wa_template: e.target.value.trim() || null })} />
            <Link href="/dashboard/marketing/whatsapp">Manage WhatsApp templates</Link>
          </label>
        )}
        <label>Skip invoices owing less than ({c})
          <input type="number" min={0} value={draft.min_amount} disabled={!canEdit} onChange={(e) => setDraft({ ...draft, min_amount: Number(e.target.value) })} />
        </label>
        {!data.online_payments && <p className="muted">Reminders go out without a pay link until online payments are on (Shop settings &gt; Card payments).</p>}
        {canEdit && <div><button type="button" disabled={saving} onClick={() => save()}>{saving ? 'Saving…' : 'Save'}</button></div>}
      </section>

      <section className="card" aria-label="Recent reminders">
        <strong>Recent reminders</strong>
        {data.recent.length === 0 ? <p className="muted">Nothing sent yet.</p> : (
          <table>
            <thead><tr><th>When</th><th>Customer</th><th>By</th><th>Result</th></tr></thead>
            <tbody>{data.recent.map((r, i) => (
              <tr key={`${r.invoice_id}-${r.at}-${i}`}>
                <td>{new Date(r.at).toLocaleString()}</td><td>{r.to || '—'}</td><td>{r.channel}</td>
                <td>{r.status}{r.error ? `: ${r.error}` : ''}</td>
              </tr>))}</tbody>
          </table>
        )}
      </section>
    </div>
  );
}
