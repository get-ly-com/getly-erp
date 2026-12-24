import { FormEvent, useState } from 'react';
import Modal from '@/components/Modal';
import { money } from '@/lib/partnerMoney';
import { type DealWork, LOST_REASONS, STAGE_NAMES, dueLabel } from '@/lib/partnerWork';
import { platformApi } from '@/lib/platform';

export type PartnerDeal = {
  id: string; customer_name: string; country: string; stage: string; annual_value: number; currency: string; source: string;
  tenant_id: string | null; company: string | null; partner: string;
};
type Link = (deal: string, tenant: string, company: string) => Promise<unknown>;

// Partners' deals. One a partner typed in earns only after it is linked here to the real company.
export default function PartnerDeals({ deals, work, onLink }: { deals: PartnerDeal[]; work?: Record<string, DealWork>; onLink: Link }) {
  const [linking, setLinking] = useState<PartnerDeal | null>(null);
  return (
    <section>
      <h2>Deals</h2>
      <p className="muted">A deal is won when the customer pays. Deals from a partner’s link or a lead know their company; link the others yourself.</p>
      <div style={{ overflowX: 'auto' }}><table>
        <thead><tr><th>Customer</th><th>Partner</th><th>Country</th><th>Stage</th><th>Yearly value</th>{work && <th>Next step</th>}<th>Company in ErpJoy</th></tr></thead>
        <tbody>
          {deals.length === 0 && <tr><td colSpan={7}>No deals yet.</td></tr>}
          {deals.map((d) => (
            <tr key={d.id}>
              <td>{d.customer_name}</td><td>{d.partner}</td><td>{d.country}</td><td>{STAGE_NAMES[d.stage] || d.stage}</td>
              <td>{money(d.annual_value, d.currency)}{d.stage !== 'won' && <small className="muted"> estimate</small>}</td>
              {work && <td><NextStep work={work[d.id]} /></td>}
              <td>{d.tenant_id ? d.company || 'Linked' : d.stage === 'lost' ? '—' : <button onClick={() => setLinking(d)}>Link company</button>}</td>
            </tr>
          ))}
        </tbody>
      </table></div>
      {linking && <LinkCompany deal={linking} onClose={() => setLinking(null)} onLink={onLink} />}
    </section>
  );
}

function NextStep({ work }: { work?: DealWork }) {
  if (work?.lost_reason) return <>{LOST_REASONS[work.lost_reason]}{work.lost_note && <><br /><small className="muted">{work.lost_note}</small></>}</>;
  if (!work?.next_step) return <>—</>;
  const due = dueLabel(work.next_on);
  return <>{work.next_step}<br /><small className={due.late ? 'late' : 'muted'}>{due.text}</small></>;
}

function LinkCompany({ deal, onClose, onLink }: { deal: PartnerDeal; onClose: () => void; onLink: Link }) {
  const [query, setQuery] = useState(deal.customer_name);
  const [found, setFound] = useState<{ id: string; name: string }[] | null>(null);
  const [error, setError] = useState('');
  const search = async (e: FormEvent) => {
    e.preventDefault();
    try { setFound((await platformApi.companies(query.trim()) || []).slice(0, 10)); setError(''); }
    catch (err: any) { setError(err?.message || 'Could not search'); }
  };
  return (
    <Modal title={`Which company is ${deal.customer_name}?`} onClose={onClose}>
      <p className="muted">{deal.partner} earns on payments this company has made since the deal was registered, and on later ones. Once it is won, the company can’t be changed.</p>
      <form onSubmit={search} style={{ display: 'flex', gap: 8 }}>
        <input aria-label="Company name" required value={query} onChange={(e) => setQuery(e.target.value)} />
        <button type="submit">Search</button>
      </form>
      {error && <p role="alert">{error}</p>}
      {found?.length === 0 && <p>No company found. Check the spelling, or wait until the customer signs up.</p>}
      <ul>{(found || []).map((c) => (
        <li key={c.id}>{c.name} <button onClick={() => { onClose(); onLink(deal.id, c.id, c.name); }}>Link</button></li>
      ))}</ul>
      <button onClick={onClose}>Close</button>
    </Modal>
  );
}
