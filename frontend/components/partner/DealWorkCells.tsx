import { useState } from 'react';
import Modal from '@/components/Modal';
import type { Act } from '@/components/partner/StartChecklist';
import { type DealWork, LOST_REASONS, type LostReason, dueLabel, isoDay } from '@/lib/partnerWork';

type Deal = { id: string; customer_name: string; stage: string };

// Who to call. When the customer did not share it, ErpJoy makes the introduction.
export function DealContact({ deal, work, act }: { deal: Deal; work?: DealWork; act: Act }) {
  if (work?.contact) return <><br /><small>{work.contact.name && `${work.contact.name}, `}<a href={`mailto:${work.contact.email}`}>{work.contact.email}</a></small></>;
  if (work?.declined && deal.stage !== 'lost') return <><br /><small className="muted">Asked not to be contacted by partners</small></>;
  if (!work?.lead || ['won', 'lost'].includes(deal.stage)) return null;
  return <><br />{work.intro_asked ? <small className="muted">We are introducing you</small>
    : <button type="button" className="small" onClick={() => act('portal_ask_intro', { p_deal: deal.id })}>Ask us to introduce you</button>}</>;
}

export function DealNextStep({ deal, work, act, error }: { deal: Deal; work?: DealWork; act: Act; error?: string }) {
  const [open, setOpen] = useState(false);
  const [step, setStep] = useState('');
  const [on, setOn] = useState('');
  if (deal.stage === 'lost') return <small className="muted">{work?.lost_reason ? LOST_REASONS[work.lost_reason] : 'Lost'}{work?.lost_note && `: ${work.lost_note}`}</small>;
  if (work?.declined && deal.stage !== 'won') return <small className="muted">Please do not contact them. You can mark this deal as lost.</small>;
  const due = dueLabel(work?.next_on || null);
  return (
    <>
      {work?.next_step ? <>{work.next_step} <small className={due.late ? 'late' : 'muted'}>{due.text}</small></> : <span className="muted">No next step</span>}{' '}
      <button type="button" className="small" aria-label={`Change the next step for ${deal.customer_name}`}
        onClick={() => { setStep(work?.next_step || ''); setOn(work?.next_on && work.next_on >= isoDay() ? work.next_on : isoDay()); setOpen(true); }}>Change</button>
      {open && (
        <Modal title={`Next step for ${deal.customer_name}`} onClose={() => setOpen(false)}>
          <form style={{ display: 'grid', gap: 12 }} onSubmit={async (e) => { e.preventDefault(); if (await act('portal_deal_next', { p_deal: deal.id, p_step: step, p_on: on })) setOpen(false); }}>
            <label>What will you do next?<input required maxLength={200} value={step} onChange={(e) => setStep(e.target.value)} /></label>
            <label>On which day?<input required type="date" min={isoDay()} value={on} onChange={(e) => setOn(e.target.value)} /></label>
            <p className="muted" style={{ margin: 0 }}>We email you that morning.</p>
            {error && <p role="alert">{error}</p>}
            <div style={{ display: 'flex', gap: 8 }}><button type="submit" className="primary">Save</button><button type="button" onClick={() => setOpen(false)}>Close</button></div>
          </form>
        </Modal>
      )}
    </>
  );
}

export function LostDeal({ deal, act, error, onClose }: { deal: Deal; act: Act; error?: string; onClose: () => void }) {
  const [reason, setReason] = useState<LostReason | ''>('');
  const [note, setNote] = useState('');
  return (
    <Modal title={`Why was ${deal.customer_name} lost?`} onClose={onClose}>
      <form style={{ display: 'grid', gap: 12 }} onSubmit={async (e) => { e.preventDefault(); if (await act('portal_deal_stage', { p_deal: deal.id, p_stage: 'lost', p_reason: reason, p_note: note })) onClose(); }}>
        <label>Main reason<select required value={reason} onChange={(e) => setReason(e.target.value as LostReason)}>
          <option value="">Choose one</option>{Object.entries(LOST_REASONS).map(([key, label]) => <option key={key} value={key}>{label}</option>)}</select></label>
        <label>What did they say? (optional)<textarea rows={3} maxLength={500} value={note} onChange={(e) => setNote(e.target.value)} /></label>
        <p className="muted" style={{ margin: 0 }}>Your answer helps us fix what loses deals.</p>
        {error && <p role="alert">{error}</p>}
        <div style={{ display: 'flex', gap: 8 }}><button type="submit" className="danger">Mark as lost</button><button type="button" onClick={onClose}>Keep the deal</button></div>
      </form>
    </Modal>
  );
}
