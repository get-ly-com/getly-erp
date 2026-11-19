import { FormEvent, useEffect, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/partners.module.css';

// Leads shared with partners: badges, the offer form, and the card on a CRM lead.

export const SHARE_STATUS: Record<string, [string, string]> = {
  offered: ['pending', 'Waiting for answer'],
  accepted: ['approved', 'Working it'],
  declined: ['rejected', 'Declined'],
  won: ['won', 'Won'],
  lost: ['lost', 'Lost'],
  expired: ['void', 'No answer in time'],
  withdrawn: ['inactive', 'Taken back']
};

export function ShareBadge({ status }: { status: string }) {
  const [tone, label] = SHARE_STATUS[status] || ['', status];
  return <span className={`badge ${tone}`}>{label}</span>;
}

export const timeLeft = (until: string) => {
  const ms = new Date(until).getTime() - Date.now();
  if (ms <= 0) return 'Time is up';
  const hours = Math.round(ms / 3600000);
  if (hours < 1) return 'Less than an hour left';
  if (hours < 48) return `${hours} ${hours === 1 ? 'hour' : 'hours'} left`;
  return `${Math.round(hours / 24)} days left`;
};

const WINDOWS = [[4, '4 hours'], [24, '1 day'], [48, '2 days'], [72, '3 days'], [168, '1 week']] as const;

export function OfferForm({ lead, leads, partners, onClose, onSaved }: {
  lead: { id: string; name: string } | null; leads: any[]; partners: any[]; onClose: () => void; onSaved: () => void;
}) {
  const ready = partners.filter((p) => p.portal);
  const [leadId, setLeadId] = useState(lead?.id || leads[0]?.id || '');
  const [partner, setPartner] = useState(ready[0]?.id || '');
  const [hours, setHours] = useState(48);
  const [notes, setNotes] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('market', 'offer_lead', { p_lead: leadId, p_partner: partner, p_hours: hours, p_notes: notes });
        const who = partners.find((p) => p.id === partner)?.name || 'The partner';
        toast.success('Lead shared', { detail: `${who} can see it in their portal and has ${WINDOWS.find(([h]) => h === hours)?.[1] || `${hours} hours`} to answer` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={lead ? `Share ${lead.name}` : 'Share a lead'} onClose={onClose}>
      <form onSubmit={submit}>
        {ready.length === 0 && <p className="notice" style={{ marginTop: 0 }}>None of your active partners has a portal link yet. Make one on their partner page first.</p>}
        <div className="form-grid">
          {!lead && (
            <label style={{ gridColumn: '1 / -1' }}>Lead
              <select required value={leadId} onChange={(e) => setLeadId(e.target.value)}>
                {leads.map((l) => <option key={l.id} value={l.id}>{l.name}{l.company_name ? ` (${l.company_name})` : ''}</option>)}
              </select>
            </label>
          )}
          <label>Partner
            <select required value={partner} onChange={(e) => setPartner(e.target.value)}>
              {ready.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
            </select>
          </label>
          <label>Time to answer
            <select value={hours} onChange={(e) => setHours(Number(e.target.value))}>
              {WINDOWS.map(([h, label]) => <option key={h} value={h}>{label}</option>)}
            </select>
          </label>
          <label style={{ gridColumn: '1 / -1' }}>Note for the partner (optional)
            <textarea rows={3} maxLength={2000} value={notes} onChange={(e) => setNotes(e.target.value)} placeholder="What you know about them and why this partner is a good fit" />
          </label>
        </div>
        <p className="muted small">The partner sees the name and company first. Email and phone show once they accept. If they don’t answer in time, the offer closes and you can share it with someone else.</p>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button className="primary" disabled={busy || !partner || !leadId}>Share lead</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// On a CRM lead: which partner has it, and what they've reported back
export function PartnerLeadCard({ leadId, open, canEdit }: { leadId: string; open: boolean; canEdit: boolean }) {
  const [history, setHistory] = useState<any[] | null>(null);
  const [partners, setPartners] = useState<any[]>([]);
  const [offering, setOffering] = useState(false);
  const load = async () => {
    try {
      setHistory(await rpc<any[]>('market', 'lead_partner_history', { p_lead: leadId }));
    } catch {
      setHistory([]); // No partner access: the card stays hidden
    }
  };
  useEffect(() => { load(); }, [leadId]); // eslint-disable-line react-hooks/exhaustive-deps

  const startOffer = async () => {
    try {
      const data = await rpc<any>('market', 'lead_shares', {});
      setPartners(data?.partners || []);
      setOffering(true);
    } catch (err: any) {
      toast.error(err.message);
    }
  };

  if (!history) return null;
  const live = history.find((x) => x.status === 'offered' || x.status === 'accepted');
  if (history.length === 0 && !(open && canEdit)) return null;

  return (
    <div className="card">
      <div className={s.cardHead}>
        <div>
          <h2>Partner</h2>
          <p className="muted">{live ? `${live.partner} ${live.status === 'offered' ? 'has been offered this lead' : 'is working this lead'}.` : 'Hand this lead to a partner. They answer from their portal.'}</p>
        </div>
        {open && canEdit && !live && <button onClick={startOffer}>Share with a partner</button>}
      </div>
      {history.map((x) => (
        <div key={x.id} style={{ marginTop: 8 }}>
          <div><strong>{x.partner}</strong> <ShareBadge status={x.status} />{x.status === 'offered' && <span className="muted small"> · {timeLeft(x.respond_by)}</span>}</div>
          {x.notes && <p className="muted small" style={{ margin: '4px 0' }}>Your note: {x.notes}</p>}
          <ul className={s.sub} style={{ margin: '4px 0 0', paddingLeft: 18 }}>
            {(x.updates || []).map((u: any, i: number) => (
              <li key={i}>{formatDate(u.created_at)}: {u.by_partner ? `${x.partner}: ` : ''}{u.body || SHARE_STATUS[u.status || '']?.[1] || ''}{u.status === 'declined' && x.decline_reason && !u.body ? ` (${x.decline_reason})` : ''}</li>
            ))}
          </ul>
        </div>
      ))}
      {offering && <OfferForm lead={{ id: leadId, name: 'this lead' }} leads={[]} partners={partners} onClose={() => setOffering(false)} onSaved={load} />}
    </div>
  );
}
