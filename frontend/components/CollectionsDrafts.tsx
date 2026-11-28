import { useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import { money } from '@/lib/planning';
import useSubmit from '@/lib/useSubmit';

// One ready-to-send reminder per overdue customer on a collections proposal (migration 1643).
// Preview, edit, leave out, then a person approves and sends through the existing reminder path.
// Renders nothing (and tells the parent) when the drafts function isn't there, so the page stays as it was.

type Invoice = { invoice_id: string; number: string; due_date: string; days_overdue: number; amount: number; currency: string; base_amount: number };
type Draft = {
  customer_id: string; customer: string; email: string | null; invoices: Invoice[]; base_total: number; currency: string;
  tone: 'friendly' | 'firm' | 'final'; tone_why: string; level: string; wording: string; subject: string; body: string;
  prior_reminders: number; flag?: string;
};
type Data = { email_connected: boolean; currency: string; base_total: number; drafts: Draft[]; flagged: Draft[] };

const TONE: Record<Draft['tone'], string> = { friendly: 'Friendly', firm: 'Firm', final: 'Final' };

export default function CollectionsDrafts({ proposalId, manager, onReady, onDone }: {
  proposalId: string; manager: boolean; onReady: (ok: boolean) => void; onDone: () => void;
}) {
  const [data, setData] = useState<Data | null>(null);
  const [edits, setEdits] = useState<Record<string, { subject: string; body: string }>>({});
  const [skip, setSkip] = useState<string[]>([]);
  const [open, setOpen] = useState<string | null>(null);
  const [note, setNote] = useState('');
  const busy = useSubmit();

  useEffect(() => {
    let live = true;
    rpc<Data>('planning', 'collections_drafts', { p_proposal: proposalId })
      .then((d) => { if (live) { setData(d); onReady(true); } })
      .catch(() => { if (live) { setData(null); onReady(false); } });
    return () => { live = false; };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [proposalId]);

  if (!data) return null;

  const textOf = (d: Draft) => edits[d.customer_id] || { subject: d.subject, body: d.body };
  const setText = (d: Draft, patch: Partial<{ subject: string; body: string }>) =>
    setEdits((e) => ({ ...e, [d.customer_id]: { ...textOf(d), ...patch } }));
  const chosen = data.drafts.filter((d) => !skip.includes(d.customer_id));
  const total = chosen.reduce((s, d) => s + Number(d.base_total), 0);

  const polish = (d: Draft) => busy.run(async () => {
    try {
      const [{ data: s }, tenant] = await Promise.all([getSupabase().auth.getSession(), currentTenantId()]);
      const t = textOf(d);
      const r = await fetch('/api/brain/collections-polish', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${s.session?.access_token || ''}` },
        body: JSON.stringify({ tenant, proposal: proposalId, customer: d.customer_id, subject: t.subject, body: t.body })
      });
      const j = await r.json().catch(() => null);
      if (!r.ok) throw new Error(j?.error || 'Could not polish the wording');
      if (!j.ai) { toast.info('Kept the plain wording', { detail: j.note || 'AI is off for your company. Turn it on in Settings → AI to use this.' }); return; }
      setText(d, { subject: j.subject, body: j.body });
      toast.success('Wording polished', { detail: 'Check it before sending.' });
    } catch (err: any) { toast.error('Not polished', { detail: err.message }); }
  });

  const send = () => busy.run(async () => {
    const changed: Record<string, { subject: string; body: string }> = {};
    for (const d of chosen) {
      const t = edits[d.customer_id];
      if (t && (t.subject !== d.subject || t.body !== d.body)) changed[d.customer_id] = t;
    }
    try {
      const r = await rpc<any>('planning', 'collections_send', { p_proposal: proposalId, p_edits: changed, p_skip: skip, p_note: note || null });
      if (r.status === 'blocked') toast.info('Held back by a limit', { detail: r.error });
      else toast.success('Approved', { detail: r.result?.message });
      onDone();
    } catch (err: any) { toast.error('Not sent', { detail: err.message }); }
  });

  return (
    <div className="stack" style={{ gap: 8 }}>
      <p className="muted small" style={{ margin: 0 }}>
        One reminder per customer, in your follow-up wording. Tone goes friendly, firm, then final with how late the oldest invoice is and how many reminders were already sent.
        {data.email_connected ? ' Nothing is sent until you approve.' : ' Email isn’t connected, so approving logs a follow-up for each customer and sends nothing.'}
      </p>
      <ul className="stack" style={{ gap: 6, listStyle: 'none', padding: 0, margin: 0 }}>
        {data.drafts.map((d) => {
          const t = textOf(d);
          const left = skip.includes(d.customer_id);
          return (
            <li key={d.customer_id} className="card" style={{ boxShadow: 'none', padding: 10, opacity: left ? 0.55 : 1 }}>
              <div className="row" style={{ gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
                {manager && <input type="checkbox" checked={!left} aria-label={`Include ${d.customer}`} onChange={(e) => setSkip((s) => (e.target.checked ? s.filter((k) => k !== d.customer_id) : [...s, d.customer_id]))} />}
                <strong>{d.customer}</strong>
                <span className={`badge ${d.tone === 'final' ? 'rejected' : d.tone === 'firm' ? 'pending' : ''}`}>{TONE[d.tone]}</span>
                <span className="num">{money(Number(d.base_total), d.currency)}</span>
                <span className="muted small">To {d.email}</span>
              </div>
              <div className="muted small">{d.invoices.map((i) => `${i.number} (${i.days_overdue} days, ${money(Number(i.base_amount), d.currency)})`).join(' · ')}</div>
              <div className="muted small">{d.tone_why}. Wording from {d.wording}.</div>
              <button className="link small" onClick={() => setOpen(open === d.customer_id ? null : d.customer_id)}>{open === d.customer_id ? 'Hide the reminder' : manager ? 'Preview and edit' : 'Preview'}</button>
              {open === d.customer_id && (
                <div className="stack" style={{ gap: 6, marginTop: 6 }}>
                  {manager ? (
                    <>
                      <label className="small">Subject<input maxLength={200} value={t.subject} onChange={(e) => setText(d, { subject: e.target.value })} /></label>
                      <label className="small">Message<textarea rows={10} maxLength={10000} value={t.body} onChange={(e) => setText(d, { body: e.target.value })} /></label>
                      <div className="row-actions">
                        <button className="small" disabled={busy.busy} onClick={() => polish(d)}>Polish wording (AI, if turned on)</button>
                        {edits[d.customer_id] && <button className="small" disabled={busy.busy} onClick={() => setEdits((e) => { const n = { ...e }; delete n[d.customer_id]; return n; })}>Back to the template</button>}
                      </div>
                    </>
                  ) : <pre>{`Subject: ${t.subject}\n\n${t.body}`}</pre>}
                </div>
              )}
            </li>
          );
        })}
      </ul>
      {data.flagged.length > 0 && (
        <div className="small">
          <strong>Not drafted</strong>
          <ul style={{ margin: '4px 0 0' }}>
            {data.flagged.map((d) => <li key={d.customer_id}>{d.customer} ({money(Number(d.base_total), d.currency)}): {d.flag}</li>)}
          </ul>
        </div>
      )}
      {manager ? (
        <div className="stack" style={{ gap: 6 }}>
          <label className="small">Note for the audit trail (optional)<input maxLength={1000} value={note} onChange={(e) => setNote(e.target.value)} /></label>
          <div className="row-actions">
            <button className="primary" disabled={busy.busy || chosen.length === 0} onClick={send}>
              {data.email_connected ? `Approve and send ${chosen.length} reminder${chosen.length === 1 ? '' : 's'}` : 'Approve and log follow-ups'}
            </button>
            <span className="muted small">{money(total, data.currency)} overdue{skip.length ? `, ${skip.length} left out` : ''}</span>
          </div>
        </div>
      ) : <p className="muted small" style={{ margin: 0 }}>Waiting for an owner or admin to approve.</p>}
    </div>
  );
}
