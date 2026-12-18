import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AddToSequence from '@/components/AddToSequence';
import AppShell from '@/components/AppShell';
import Billing from '@/components/Billing';
import CrmNav from '@/components/CrmNav';
import { TagChips, useTags } from '@/components/Tags';
import { ContactForm, DealForm } from '@/components/CrmForms';
import { CustomValues } from '@/components/CustomFields';
import { CrmIcon, RecordHeader, RecordSkeleton } from '@/components/CrmRecord';
import EmailTracking from '@/components/EmailTracking';
import ContactPageViews from '@/components/tracking/ContactPageViews';
import ContactScore from '@/components/ContactScore';
import EmptyState from '@/components/EmptyState';
import { toast } from '@/components/Toast';
import NextActions from '@/components/NextActions';
import RecordTimeline from '@/components/RecordTimeline';
import Timeline from '@/components/Timeline';
import { ClientForms } from '@/components/WaiverSign';
import { api, money, queryId } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import { whatsappLink, whatsappNumber } from '@/lib/whatsapp';
import styles from '@/styles/crm.module.css';
import ErrorNotice from '@/components/ErrorNotice';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Contact() {
  return <AppShell><ContactApp /></AppShell>;
}

function ContactApp() {
  const router = useRouter();
  const id = queryId(router.query.id);
  const [contact, setContact] = useState<any>(null);
  const [deals, setDeals] = useState<any[]>([]);
  const [error, setError] = useState('');
  const tags = useTags();
  const [editing, setEditing] = useState(false);
  const [adding, setAdding] = useState(false);
  const [sequencing, setSequencing] = useState(false);

  const load = async () => {
    try {
      const [row, dealRows] = await Promise.all([api.get(`/api/crm/contacts/${id}`), api.get(`/api/crm/deals?contact_id=${id}`)]);
      setContact(row);
      setDeals(dealRows);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    if (id) load();
  }, [id]);

  const { busy, run: once } = useSubmit();
  const remove = () => once(async () => {
    if (!(await confirmDialog(`Delete ${contact.name}? Their deals and timeline stay.`))) return;
    try {
      await api.delete(`/api/crm/contacts/${id}`);
      toast.success('Contact deleted', { detail: contact.name });
      router.push('/dashboard/crm/contacts');
    } catch (err: any) {
      setError(err.message);
    }
  });

  return (
    <div className="stack">
      <CrmNav />
      <ErrorNotice message={error} onRetry={load} />
      {!contact && !error && <RecordSkeleton />}
      {contact && (
        <>
          <RecordHeader
            name={contact.name}
            line={(contact.job_title || contact.company) && (
              <>
                {contact.job_title}
                {contact.job_title && contact.company && ' at '}
                {contact.company && <Link href={`/dashboard/crm/company/${contact.company.id}`}>{contact.company.name}</Link>}
              </>
            )}
            chips={[
              contact.email && { icon: 'mail', label: contact.email, href: `mailto:${contact.email}`, external: true, title: 'Write an email' },
              contact.phone && { icon: 'phone', label: contact.phone, href: `tel:${contact.phone}`, external: true, title: 'Call' },
              contact.source && { icon: 'globe', label: contact.source, title: 'Source' },
              contact.campaign && { icon: 'target', label: contact.campaign, title: 'Campaign' },
              deals.length > 0 && { icon: 'deal', label: `${deals.length} ${deals.length === 1 ? 'deal' : 'deals'}` }
            ]}
            tags={contact.tags?.length ? <TagChips ids={contact.tags} tags={tags} /> : null}
            actions={(
              <>
                {whatsappNumber(contact.phone) && (
                  <a className="button" href={whatsappLink(contact.phone)} target="_blank" rel="noopener noreferrer"
                    title="Opens a WhatsApp chat with this number"><CrmIcon name="whatsapp" />Send on WhatsApp</a>
                )}
                <button aria-label={`Add ${contact.name} to a sequence`} onClick={() => setSequencing(true)}>Add to sequence</button>
                <Link className="button" href={`/dashboard/crm/calls?contact=${contact.id}`}>Log a call</Link>
                <button onClick={() => setEditing(true)}>Edit</button>
                <button disabled={busy} className="danger ghost" aria-label={`Delete ${contact.name}`} onClick={remove}>Delete</button>
                <button className="primary" onClick={() => setAdding(true)}>New deal</button>
              </>
            )}
          />

          {(() => {
            const openDeals = deals.filter((deal) => deal.stage?.kind === 'open');
            const lateDeal = openDeals.find((deal) => deal.expected_close && deal.expected_close < new Date().toISOString().slice(0, 10));
            const line = !contact.email && !contact.phone
              ? <><strong>No email or phone on file.</strong> Add one so you can reach {contact.name.split(' ')[0]}.</>
              : lateDeal
                ? <><strong>{lateDeal.title} is past its expected close.</strong> Update the stage or give it a new date.</>
                : !contact.company
                  ? <><strong>Not linked to a company.</strong> Link one so deals roll up to the account.</>
                  : null;
            if (!line) return null;
            return (
              <div className={styles.attention} role="note">
                <span className="grow">{line}</span>
                {lateDeal ? <Link className="button" href={`/dashboard/crm/deal/${lateDeal.id}`}>Open the deal</Link>
                  : <button type="button" onClick={() => setEditing(true)}>{!contact.email && !contact.phone ? 'Add details' : 'Link a company'}</button>}
              </div>
            );
          })()}
          <NextActions kind="contact" id={contact.id} />
          {contact.notes && <div className="card wrap">{contact.notes}</div>}
          <CustomValues entity="contact" values={contact.custom} />
          <div className="card table-wrap">
            <div className={styles.cardHead}><h2>Deals</h2></div>
            <table>
              <tbody>
                {deals.length === 0 && (
                  <tr><td><EmptyState compact icon="deal" title="No deals yet" line={`When ${contact.name.split(' ')[0]} wants to buy, start a deal to track it.`}
                    action={{ label: 'New deal', onClick: () => setAdding(true) }} /></td></tr>
                )}
                {deals.map((deal) => (
                  <tr key={deal.id}>
                    <td className="wrap"><Link href={`/dashboard/crm/deal/${deal.id}`}>{deal.title}</Link></td>
                    <td><span className={`badge ${deal.stage?.kind}`}>{deal.stage?.name}</span></td>
                    <td className="num">{money(deal.value)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <Billing query={`contact_id=${contact.id}`} />
          <ClientForms contactId={contact.id} />
          <RecordTimeline kind="contact" id={contact.id} name={contact.name} />
          <EmailTracking contactId={contact.id} />
          <ContactScore contactId={contact.id} />
          <ContactPageViews contactId={contact.id} />
          <Timeline links={{ contact_id: contact.id }} />
          {editing && <ContactForm initial={contact} onClose={() => setEditing(false)} onSaved={async () => { toast.success('Saved'); await load(); }} />}
          {sequencing && <AddToSequence contactId={contact.id} onClose={() => setSequencing(false)} />}
          {adding && <DealForm initial={{ contact_id: contact.id }} onClose={() => setAdding(false)} onSaved={async () => { toast.success('Deal added'); await load(); }} />}
        </>
      )}
    </div>
  );
}
