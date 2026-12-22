import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import PropertyNav, { PersonField, Photo, crm, styles as s, usePeople, when } from '@/components/property/kit';
import { useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { Card, priceText, whatsappLink } from '@/lib/property';
import useSubmit from '@/lib/useSubmit';

export default function CollectionsPage() {
  return (
    <AppShell>
      <Collections />
    </AppShell>
  );
}

function Collections() {
  const router = useRouter();
  const account = useAccount();
  const { data, error, reload } = useRpc<any[]>('crm', 'property_collections_overview');
  const [form, setForm] = useState<{ contact: string; listings: string[] } | null>(null);
  const { contact, listings } = router.query;
  useEffect(() => {
    if (router.isReady && (contact || listings)) {
      setForm({
        contact: String(contact || ''),
        listings: String(listings || '')
          .split(',')
          .filter(Boolean),
      });
      router.replace('/dashboard/property/collections', undefined, { shallow: true });
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [router.isReady, contact, listings]);
  const stop = async (c: any) => {
    if (
      !(await confirmDialog(`Stop the link for ${c.name}? It stops opening straight away.`, {
        confirmLabel: 'Stop link',
      }))
    )
      return;
    try {
      await crm('stop_property_collection', { p_id: c.id });
      toast.success('Link stopped');
      reload();
    } catch (err: any) {
      toast.error('Could not stop it', { detail: err.message });
    }
  };
  if (!data)
    return (
      <div className="stack">
        <PropertyNav />
        {error ? (
          <ErrorNotice title="Collections didn’t load" message={error} onRetry={reload} />
        ) : (
          <SkeletonTable rows={4} columns={3} />
        )}
      </div>
    );
  const begin = () => setForm({ contact: '', listings: [] });
  return (
    <div className="stack">
      <PageHead
        title="Private collections"
        line="A page made for one client. Off-market homes can go in, and only people with the link can open it."
      >
        {account?.canEdit && (
          <button className="primary" onClick={begin}>
            New collection
          </button>
        )}
      </PageHead>
      <PropertyNav />
      {error && <ErrorNotice message={error} onRetry={reload} />}
      {data.length === 0 ? (
        <EmptyState
          icon="docs"
          title="Show a client a few homes, privately"
          line="Pick the homes, send the link, and see which ones they say yes to."
          action={account?.canEdit ? { label: 'New collection', onClick: begin } : undefined}
        />
      ) : (
        data.map((c) => (
          <section key={c.id} className="card">
            <div className={s.between}>
              <div>
                <h2>{c.title}</h2>
                <p className="muted small">
                  For <Link href={`/dashboard/crm/contact/${c.contact_id}`}>{c.name}</Link>.{' '}
                  {c.opens
                    ? `Opened ${c.opens} time${c.opens === 1 ? '' : 's'}, last ${when(c.last_opened_at)}.`
                    : 'Not opened yet.'}
                </p>
              </div>
              <div className={s.row}>
                <span className={`badge ${c.live ? 'active' : 'expired'}`}>
                  {c.stopped
                    ? 'Stopped'
                    : c.live
                      ? `Open until ${formatDate(c.expires_on)}`
                      : `Ended ${formatDate(c.expires_on)}`}
                </span>
                {c.live && account?.canEdit && (
                  <button className="small" onClick={() => stop(c)}>
                    Stop link
                  </button>
                )}
              </div>
            </div>
            <ul className={s.list}>
              {c.homes.map((h: any) => (
                <li key={h.listing_id}>
                  <span className={s.thumb}>
                    <Photo src={h.photo} />
                  </span>
                  <div className={s.grow}>
                    <Link href={`/dashboard/property/listings/${h.listing_id}`}>{h.title}</Link>
                    {h.is_private && <span className="muted small">Off-market</span>}
                    {h.comment && <span className="small">“{h.comment}”</span>}
                  </div>
                  <strong className={h.answer ? '' : 'muted'}>
                    {h.answer === 'yes' ? 'Wants to see it' : h.answer === 'no' ? 'Not for them' : 'No answer yet'}
                  </strong>
                </li>
              ))}
            </ul>
          </section>
        ))
      )}
      {form && (
        <NewCollection
          start={form}
          onClose={() => {
            setForm(null);
            reload();
          }}
        />
      )}
    </div>
  );
}

function NewCollection({ start, onClose }: { start: { contact: string; listings: string[] }; onClose: () => void }) {
  const people = usePeople();
  const { data } = useRpc<{ currency: string; listings: Card[] }>('crm', 'property_listings_overview');
  const [f, setF] = useState({ contact_id: start.contact, title: 'Selected for you', message: '', days: '14' });
  const [chosen, setChosen] = useState<string[]>(start.listings);
  const [link, setLink] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const homes = (data?.listings || []).filter((l) => ['draft', 'available', 'under_offer'].includes(l.status));
  const person = (people || []).find((p) => p.id === f.contact_id);
  const make = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      setError('');
      try {
        const made = await crm<{ link: string }>('create_property_collection', { p_data: { ...f, listings: chosen } });
        setLink(`${window.location.origin}/homes/private/${made.link}`);
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  const copy = async () => {
    try {
      await navigator.clipboard.writeText(link);
      toast.success('Link copied');
    } catch {
      toast.error('Could not copy it', { detail: 'Select the link and copy it by hand.' });
    }
  };
  const chat = whatsappLink(person?.phone, `${f.title}: ${link}`);
  if (link)
    return (
      <Modal title="The link is ready" onClose={onClose}>
        <div className="stack">
          <p>
            Copy it now. For privacy we keep no copy, so it can’t be shown again. If it gets lost, stop this one and
            make another.
          </p>
          <div className={s.linkBox}>
            <input readOnly aria-label="Private link" value={link} onFocus={(e) => e.target.select()} />
            <button className="primary" onClick={copy}>
              Copy
            </button>
          </div>
          <div className={s.row}>
            {chat && (
              <a className="button" href={chat} target="_blank" rel="noreferrer">
                Send on WhatsApp
              </a>
            )}
            {person?.email && (
              <a
                className="button"
                href={`mailto:${person.email}?subject=${encodeURIComponent(f.title)}&body=${encodeURIComponent(link)}`}
              >
                Send by email
              </a>
            )}
            <button onClick={onClose}>Done</button>
          </div>
        </div>
      </Modal>
    );
  return (
    <Modal title="New private collection" onClose={onClose} wide>
      <form onSubmit={make} className="stack">
        <div className="form-grid">
          <PersonField
            label="Client"
            required
            value={f.contact_id}
            onChange={(v) => setF({ ...f, contact_id: v })}
            people={people}
          />
          <label>
            Title
            <input required maxLength={120} value={f.title} onChange={(e) => setF({ ...f, title: e.target.value })} />
          </label>
          <label>
            Link lasts (days)
            <input
              type="number"
              min={1}
              max={180}
              required
              value={f.days}
              onChange={(e) => setF({ ...f, days: e.target.value })}
            />
          </label>
        </div>
        <label>
          A note to them
          <textarea
            rows={3}
            maxLength={2000}
            value={f.message}
            onChange={(e) => setF({ ...f, message: e.target.value })}
          />
        </label>
        <fieldset className={s.fieldset}>
          <legend>Homes ({chosen.length} chosen)</legend>
          {!data ? (
            <SkeletonTable rows={2} columns={3} />
          ) : homes.length === 0 ? (
            <p className="muted">Add a listing first.</p>
          ) : (
            <div className={s.picks}>
              {homes.map((l) => (
                <label key={l.id} className={s.pick}>
                  <input
                    type="checkbox"
                    checked={chosen.includes(l.id)}
                    onChange={(e) => setChosen(e.target.checked ? [...chosen, l.id] : chosen.filter((x) => x !== l.id))}
                  />
                  <span className={s.thumb}>
                    <Photo src={l.photo} />
                  </span>
                  <span className={s.grow} style={{ flex: 1 }}>
                    <span>{l.title}</span>
                    <span className="muted small">
                      {priceText(l, data.currency)}
                      {l.is_private ? ', off-market' : ''}
                    </span>
                  </span>
                </label>
              ))}
            </div>
          )}
        </fieldset>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button type="button" onClick={onClose}>
            Cancel
          </button>
          <button className="primary" disabled={busy || chosen.length === 0}>
            {busy ? 'Making…' : 'Make the link'}
          </button>
        </div>
      </form>
    </Modal>
  );
}
