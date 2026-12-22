import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useState } from 'react';
import { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { crm, styles as s, when } from '@/components/property/kit';
import { toast } from '@/components/Toast';
import { formatDate, today } from '@/lib/api';
import { FINANCE, wholeMoney } from '@/lib/property';
import useSubmit from '@/lib/useSubmit';

export type Offer = {
  id: string;
  listing_id?: string;
  title?: string;
  asking?: number | null;
  contact_id: string;
  name: string;
  amount: number;
  finance: string;
  conditions: string | null;
  good_until: string | null;
  status: string;
  history: { what: string; amount?: number | null; note?: string | null; at: string; by?: string | null }[];
};
type Action = 'counter' | 'raise' | 'accept' | 'decline' | 'withdraw';
const STATUS: Record<string, [string, string]> = {
  open: ['Waiting for an answer', 'waiting'],
  countered: ['Counter-offer sent', 'sent'],
  accepted: ['Accepted', 'accepted'],
  declined: ['Declined', 'declined'],
  withdrawn: ['Withdrawn', 'closed'],
};
const DID: Record<string, string> = {
  offered: 'Offer',
  'fell through': 'Deal fell through',
  counter: 'Owner countered',
  raise: 'Buyer raised',
  accept: 'Accepted',
  decline: 'Declined',
  withdraw: 'Buyer withdrew',
};
const TITLE: Record<Action, string> = {
  counter: 'Send a counter-offer',
  raise: 'New figure or date from the buyer',
  accept: 'Accept this offer',
  decline: 'Decline this offer',
  withdraw: 'The buyer withdrew',
};

export default function OfferRow({
  offer: o,
  currency,
  onChanged,
}: {
  offer: Offer;
  currency: string;
  onChanged: () => void;
}) {
  const router = useRouter();
  const account = useAccount();
  const [doing, setDoing] = useState<Action | null>(null);
  const [amount, setAmount] = useState('');
  const [note, setNote] = useState('');
  const [until, setUntil] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const table = [...o.history].reverse().find((h) => h.amount)?.amount ?? o.amount;
  const open = o.status === 'open' || o.status === 'countered';
  const begin = (a: Action) => {
    setDoing(a);
    setError('');
    setNote('');
    setAmount(a === 'counter' ? '' : String(table));
    setUntil(o.good_until && o.good_until >= today() ? o.good_until : '');
  };
  const hasAmount = doing === 'counter' || doing === 'raise' || doing === 'accept';
  const send = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      setError('');
      try {
        const done = await crm<{ deal_id: string | null }>('answer_property_offer', {
          p_id: o.id,
          p_action: doing,
          p_amount: hasAmount && amount ? Number(amount) : null,
          p_note: note || null,
          p_good_until: doing === 'raise' && until ? until : null,
        });
        toast.success(doing === 'accept' ? 'Offer accepted. The deal is open.' : 'Offer updated');
        setDoing(null);
        if (done?.deal_id) router.push(`/dashboard/property/deals/${done.deal_id}`);
        else onChanged();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  const gap = o.asking ? Math.round((Number(table) / Number(o.asking) - 1) * 1000) / 10 : null;
  return (
    <li>
      <div className={s.grow}>
        <strong>{wholeMoney(table, currency)}</strong>
        <span className="small">
          <Link href={`/dashboard/crm/contact/${o.contact_id}`}>{o.name}</Link>
          {o.title && o.listing_id && (
            <>
              {' '}
              for <Link href={`/dashboard/property/listings/${o.listing_id}`}>{o.title}</Link>
            </>
          )}
        </span>
        <span className="muted small">
          {[
            gap === null
              ? ''
              : gap === 0
                ? 'At the asking price'
                : `${Math.abs(gap)}% ${gap < 0 ? 'under' : 'over'} asking`,
            o.finance !== 'unknown' ? FINANCE[o.finance] : '',
            o.good_until ? `good until ${formatDate(o.good_until)}` : '',
          ]
            .filter(Boolean)
            .join(' · ')}
        </span>
        {o.conditions && <span className="small">{o.conditions}</span>}
        {o.history.length > 1 && (
          <details className="small">
            <summary>History</summary>
            {o.history.map((h, i) => (
              <div key={i}>
                {when(h.at)}: {DID[h.what] || h.what}
                {h.amount ? ` ${wholeMoney(h.amount, currency)}` : ''}
                {h.note ? `. ${h.note}` : ''}
              </div>
            ))}
          </details>
        )}
      </div>
      <div className={s.row}>
        <span className={`badge ${STATUS[o.status]?.[1] || ''}`}>{STATUS[o.status]?.[0] || o.status}</span>
        {open && account?.canEdit && (
          <>
            <button className="small primary" onClick={() => begin('accept')}>
              Accept
            </button>
            <button className="small" onClick={() => begin('counter')}>
              Counter
            </button>
            <button className="small" onClick={() => begin('raise')}>
              New figure or date
            </button>
            <button className="small" onClick={() => begin('decline')}>
              Decline
            </button>
            <button className="small" onClick={() => begin('withdraw')}>
              Withdrawn
            </button>
          </>
        )}
      </div>
      {doing && (
        <Modal title={TITLE[doing]} onClose={() => setDoing(null)}>
          <form onSubmit={send} className="stack">
            {doing === 'accept' && (
              <p>This opens a deal, marks the property under offer and lists the steps to completion.</p>
            )}
            {hasAmount && (
              <label>
                Amount ({currency})
                <input
                  type="number"
                  min={0.01}
                  step="any"
                  required
                  value={amount}
                  onChange={(e) => setAmount(e.target.value)}
                />
              </label>
            )}
            {doing === 'raise' && (
              <label>
                Good until
                <input type="date" min={today()} value={until} onChange={(e) => setUntil(e.target.value)} />
              </label>
            )}
            <label>
              Note
              <textarea rows={2} maxLength={500} value={note} onChange={(e) => setNote(e.target.value)} />
            </label>
            {error && <ErrorNotice message={error} />}
            <div className="form-actions">
              <button type="button" onClick={() => setDoing(null)}>
                Cancel
              </button>
              <button className="primary" disabled={busy}>
                {busy ? 'Saving…' : doing === 'accept' ? 'Accept offer' : 'Save'}
              </button>
            </div>
          </form>
        </Modal>
      )}
    </li>
  );
}
