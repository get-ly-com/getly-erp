import { day } from '@/lib/partnerMoney';
import { timeLeft } from '@/lib/partnerWork';

export type AdminLead = { id: string; company_name: string; country: string; trade: string | null; status: string; created_at: string; intro_asked_at: string | null;
  partner: string | null; tried: number; contact: boolean; declined?: boolean; accept_by: string | null };

const where = (l: AdminLead) => {
  if (l.status === 'routed') return `Waiting for ${l.partner}${l.accept_by ? `: ${timeLeft(l.accept_by).toLowerCase()}` : ''}`;
  if (l.status === 'accepted') return `Accepted by ${l.partner}`;
  return l.tried ? `Nobody accepted it (${l.tried} asked)` : 'No partner yet';
};

export default function PartnerLeadList({ leads }: { leads: AdminLead[] }) {
  return (
    <section>
      <h2>Leads</h2>
      <p className="muted">Each lead is offered to one partner at a time, only to partners who accepted the agreement. If the customer did not share contact details, the partner can ask you for an introduction.</p>
      <div style={{ overflowX: 'auto' }}><table>
        <thead><tr><th>Company</th><th>Country</th><th>Since</th><th>Where it is</th><th>Contact details</th></tr></thead>
        <tbody>
          {leads.length === 0 && <tr><td colSpan={5}>No open leads.</td></tr>}
          {leads.map((l) => (
            <tr key={l.id}><td>{l.company_name}{l.trade && <><br /><small className="muted">{l.trade}</small></>}</td><td>{l.country}</td><td>{day(l.created_at)}</td><td>{where(l)}</td>
              <td>{l.declined ? 'Asked not to be contacted' : l.contact ? 'Shared by the customer' : l.intro_asked_at ? <b>Please introduce {l.partner}</b> : 'Not shared'}</td></tr>
          ))}
        </tbody>
      </table></div>
    </section>
  );
}
