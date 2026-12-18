import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import { ContactForm, DealForm } from '@/components/CrmForms';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { ContactMatch, InboxRow, findContact, linkContact } from '@/lib/crmInbox';
import s from './inbox.module.css';

const VIA: Record<string, string> = { link: 'Linked to this conversation', email: 'Matched by email', phone: 'Matched by phone' };

export default function ContactPanel({ row }: { row: InboxRow }) {
  const [match, setMatch] = useState<ContactMatch | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState<'contact' | 'deal' | null>(null);

  const load = useCallback(async () => {
    try { setMatch(await findContact(row)); setError(''); }
    catch (err: any) { setError(err.message); }
  }, [row]);
  useEffect(() => { setMatch(null); setForm(null); load(); }, [load]);

  const saved = async (what: string) => { setForm(null); toast.success(what); await load(); };

  let body;
  if (error) body = <ErrorNotice title="The contact didn’t load" message={error} onRetry={load} />;
  else if (!match) body = <SkeletonText lines={3} />;
  else if (!match.matched || !match.contact) {
    body = (
      <div className="stack">
        <p className="muted">No CRM contact has {match.address ? <strong>{match.address}</strong> : 'this address'} yet.</p>
        <div className="row" style={{ gap: 8, flexWrap: 'wrap' }}>
          <button className="primary small" onClick={() => setForm('contact')}>Create contact</button>
          <button className="secondary small" onClick={() => setForm('deal')}>Create deal</button>
        </div>
      </div>
    );
  } else {
    const c = match.contact;
    body = (
      <div className="stack">
        <div>
          <Link href={`/dashboard/crm/contact/${c.id}`}><strong>{c.name}</strong></Link>
          {c.job_title && <div className="muted small">{c.job_title}</div>}
          <div className="muted small">{VIA[match.via || ''] || ''}</div>
        </div>
        {c.email && <div className="small">{c.email}</div>}
        {c.phone && <div className="small">{c.phone}</div>}
        <div>
          <div className="muted small">Company</div>
          {c.company ? <Link href={`/dashboard/crm/company/${c.company.id}`}>{c.company.name}</Link> : <span className="muted">None</span>}
          {c.company && <div className="muted small">The company page shows the full customer view.</div>}
        </div>
        <div>
          <div className="muted small">Open deals</div>
          {(match.deals || []).length === 0 ? <span className="muted">None</span> : (
            <ul style={{ margin: 0, paddingLeft: 18 }}>
              {(match.deals || []).map((d) => (
                <li key={d.id}><Link href={`/dashboard/crm/deal/${d.id}`}>{d.title}</Link>
                  <span className="muted small"> · {money(d.value ?? 0)}{d.stage ? ` · ${d.stage}` : ''}</span></li>
              ))}
            </ul>
          )}
        </div>
        <div>
          <div className="muted small">Last activity</div>
          {match.last_activity
            ? <span>{match.last_activity.subject} <span className="muted small">· {formatDate(match.last_activity.at)}</span></span>
            : <span className="muted">Nothing logged yet</span>}
        </div>
        <button className="secondary small" onClick={() => setForm('deal')}>Create deal</button>
      </div>
    );
  }

  // Fill in what the conversation already knows: the matched address, else the row's own email or phone
  const rowAddress = row.address || '';
  const email = match?.is_email ? match.address || '' : rowAddress.includes('@') ? rowAddress : '';
  const phone = match && !match.is_email ? match.phone || '' : rowAddress && !rowAddress.includes('@') ? rowAddress : '';
  const name = row.customer_name && row.customer_name !== 'Unknown' ? row.customer_name : '';

  const contactCreated = async (created?: { id?: string }) => {
    setForm(null);
    if (created?.id) {
      try {
        if (await linkContact(row, created.id)) { toast.success('Contact created and linked to this chat'); await load(); return; }
      } catch (err: any) {
        toast.error('Contact created, but not linked to this chat', { detail: err.message });
        await load();
        return;
      }
    }
    toast.success('Contact created');
    await load();
  };
  return (
    <aside className={`card stack ${s.side}`}>
      <h2 style={{ margin: 0 }}>Contact</h2>
      {body}
      {form === 'contact' && (
        <ContactForm initial={{ name, email, phone }} onClose={() => setForm(null)} onSaved={contactCreated} />
      )}
      {form === 'deal' && (
        <DealForm initial={{ title: `${row.customer_name || row.address || 'New'} deal`, contact_id: match?.contact?.id || '',
          company_id: match?.contact?.company?.id || '' }} onClose={() => setForm(null)} onSaved={() => saved('Deal created')} />
      )}
    </aside>
  );
}
