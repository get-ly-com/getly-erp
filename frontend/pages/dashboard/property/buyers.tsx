import Link from 'next/link';
import { FormEvent, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import PropertyNav, { PersonField, agentChoices, Photo, crm, styles as s, usePeople } from '@/components/property/kit';
import { useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { FINANCE, TYPES, priceText, toWords, wholeMoney } from '@/lib/property';
import useSubmit from '@/lib/useSubmit';

export default function BuyersPage() {
  return (
    <AppShell>
      <Buyers />
    </AppShell>
  );
}

const BLANK = {
  contact_id: '',
  kind: 'sale',
  min_price: '',
  max_price: '',
  min_bedrooms: '',
  min_area_sqm: '',
  types: [] as string[],
  places: '',
  must_haves: '',
  finance: 'unknown',
  timing: '',
  note: '',
  active: true,
  agent_id: '',
};

function Buyers() {
  const account = useAccount();
  const { data, error, reload } = useRpc<any>('crm', 'property_buyers_overview');
  const [editing, setEditing] = useState<any>(null);
  const [q, setQ] = useState('');
  if (!data)
    return (
      <div className="stack">
        <PropertyNav />
        {error ? (
          <ErrorNotice title="Buyers didn’t load" message={error} onRetry={reload} />
        ) : (
          <SkeletonTable rows={5} columns={4} />
        )}
      </div>
    );
  const add = () => setEditing({ ...BLANK, agent_id: account?.me.user.id || '' });
  const edit = (b: any) =>
    setEditing({
      ...Object.fromEntries(Object.keys(BLANK).map((k) => [k, b[k] ?? (BLANK as any)[k]])),
      id: b.id,
      name: b.name,
      agent: b.agent,
      places: b.places.join(', '),
      must_haves: b.must_haves.join(', '),
    });
  const list = data.buyers.filter(
    (b: any) => !q || `${b.name} ${b.places.join(' ')}`.toLowerCase().includes(q.toLowerCase()),
  );
  const budget = (b: any) =>
    b.min_price && b.max_price
      ? `${wholeMoney(b.min_price, data.currency)} to ${wholeMoney(b.max_price, data.currency)}`
      : b.max_price
        ? `Up to ${wholeMoney(b.max_price, data.currency)}`
        : b.min_price
          ? `From ${wholeMoney(b.min_price, data.currency)}`
          : '';
  const remove = async (b: any) => {
    if (
      !(await confirmDialog(`Remove what ${b.name} is looking for? The contact stays in CRM.`, {
        confirmLabel: 'Remove',
      }))
    )
      return;
    try {
      await crm('delete_property_buyer', { p_id: b.id });
      toast.success('Removed');
      reload();
    } catch (err: any) {
      toast.error('Could not remove it', { detail: err.message });
    }
  };
  return (
    <div className="stack">
      <PageHead title="Buyers and tenants" line="What each person is looking for, and which of your homes fit.">
        {account?.canEdit && (
          <button className="primary" onClick={add}>
            New buyer
          </button>
        )}
      </PageHead>
      <PropertyNav />
      {error && <ErrorNotice message={error} onRetry={reload} />}
      {data.buyers.length === 0 ? (
        <EmptyState
          icon="crm"
          title="Write down who is looking"
          line="Add a budget, places and bedrooms. Matching homes show up here straight away, off-market ones included."
          action={account?.canEdit ? { label: 'New buyer', onClick: add } : undefined}
        />
      ) : (
        <>
          {data.buyers.length > 6 && (
            <label>
              Search
              <input type="search" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Name or place" />
            </label>
          )}
          {list.length === 0 && <EmptyState compact icon="search" title="Nobody matches that search" />}
          {list.map((b: any) => (
            <section key={b.id} className="card">
              <div className={s.between}>
                <h2>
                  <Link href={`/dashboard/crm/contact/${b.contact_id}`}>{b.name}</Link>
                </h2>
                <div className={s.row}>
                  {!b.active && <span className="badge inactive">Not looking now</span>}
                  {account?.canEdit && (
                    <>
                      <button className="small" onClick={() => edit(b)}>
                        Edit
                      </button>
                      <button className="small" onClick={() => remove(b)}>
                        Remove
                      </button>
                    </>
                  )}
                </div>
              </div>
              <p>
                {[
                  b.kind === 'rent' ? 'Renting' : 'Buying',
                  budget(b),
                  b.min_bedrooms ? `${b.min_bedrooms}+ bedrooms` : '',
                  b.types.map((t: string) => TYPES[t]).join(' or '),
                  b.places.length ? `in ${b.places.join(' or ')}` : '',
                ]
                  .filter(Boolean)
                  .join(' · ')}
              </p>
              <p className="muted small">
                {[
                  b.must_haves.length ? `Must have: ${b.must_haves.join(', ')}` : '',
                  b.finance !== 'unknown' ? FINANCE[b.finance] : '',
                  b.timing,
                  b.agent ? `Agent: ${b.agent}` : '',
                  b.viewings ? `${b.viewings} viewing${b.viewings === 1 ? '' : 's'} done` : '',
                ]
                  .filter(Boolean)
                  .join(' · ')}
              </p>
              {b.note && <p className="small">{b.note}</p>}
              {b.active &&
                (b.matches.length === 0 ? (
                  <p className="muted">Nothing on the market fits yet.</p>
                ) : (
                  <ul className={s.list}>
                    {b.matches.map((m: any) => (
                      <li key={m.listing_id}>
                        <span className={s.thumb}>
                          <Photo src={m.photo} />
                        </span>
                        <div className={s.grow}>
                          <strong>
                            <Link href={`/dashboard/property/listings/${m.listing_id}`}>{m.title}</Link>
                          </strong>
                          <span className="small">
                            {priceText({ price: m.price, price_on_request: false }, data.currency)}
                            {m.is_private ? ' · Off-market' : ''}
                          </span>
                          <span className="muted small">{[...m.yes, ...m.no].join(' · ')}</span>
                        </div>
                        <strong>{m.score}%</strong>
                        {account?.canEdit && (
                          <Link
                            className="button small"
                            href={`/dashboard/property/viewings?listing=${m.listing_id}&contact=${b.contact_id}`}
                          >
                            Book viewing
                          </Link>
                        )}
                      </li>
                    ))}
                  </ul>
                ))}
              {account?.canEdit && b.active && b.matches.length > 0 && (
                <p>
                  <Link
                    href={`/dashboard/property/collections?contact=${b.contact_id}&listings=${b.matches.map((m: any) => m.listing_id).join(',')}`}
                  >
                    Send these as a private collection
                  </Link>
                </p>
              )}
            </section>
          ))}
        </>
      )}
      {editing && (
        <BuyerForm
          start={editing}
          currency={data.currency}
          onClose={() => setEditing(null)}
          onSaved={() => {
            setEditing(null);
            toast.success('Saved');
            reload();
          }}
        />
      )}
    </div>
  );
}

function BuyerForm({
  start,
  currency,
  onClose,
  onSaved,
}: {
  start: any;
  currency: string;
  onClose: () => void;
  onSaved: () => void;
}) {
  const people = usePeople();
  const { data: team } = useRpc<any>('crm', 'property_listings_overview');
  const [f, setF] = useState(start);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: unknown) => setF((x: any) => ({ ...x, [k]: v }));
  const num = (k: string, label: string, step: number | 'any' = 'any') => (
    <label>
      {label}
      <input type="number" min={0} step={step} value={f[k]} onChange={(e) => set(k, e.target.value)} />
    </label>
  );
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      setError('');
      const { id, name, agent, ...data } = f;
      try {
        await crm('save_property_buyer', {
          p_id: id || null,
          p_data: { ...data, places: toWords(f.places), must_haves: toWords(f.must_haves) },
        });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={f.id ? `What ${f.name} is looking for` : 'New buyer'} onClose={onClose} wide>
      <form onSubmit={save}>
        <div className="form-grid">
          <PersonField
            label="Person"
            required
            value={f.contact_id}
            onChange={(v) => set('contact_id', v)}
            people={people}
            known={f.name}
          />
          <label>
            Wants to
            <select value={f.kind} onChange={(e) => set('kind', e.target.value)}>
              <option value="sale">Buy</option>
              <option value="rent">Rent</option>
            </select>
          </label>
          {num('min_price', `Budget from (${currency})`)}
          {num('max_price', `Budget up to (${currency})`)}
          {num('min_bedrooms', 'Bedrooms, at least', 1)}
          {num('min_area_sqm', 'Inside area, at least (m²)')}
          <label className={s.wide}>
            Places, separated by commas
            <input
              value={f.places}
              onChange={(e) => set('places', e.target.value)}
              placeholder="Palm Jumeirah, Emirates Hills"
            />
          </label>
          <label className={s.wide}>
            Must have, separated by commas
            <input
              value={f.must_haves}
              onChange={(e) => set('must_haves', e.target.value)}
              placeholder="Pool, Sea view"
            />
          </label>
          <label>
            Paying by
            <select value={f.finance} onChange={(e) => set('finance', e.target.value)}>
              {Object.entries(FINANCE).map(([k, v]) => (
                <option key={k} value={k}>
                  {v}
                </option>
              ))}
            </select>
          </label>
          <label>
            When
            <input
              value={f.timing}
              maxLength={60}
              onChange={(e) => set('timing', e.target.value)}
              placeholder="Within 3 months"
            />
          </label>
          <label>
            Agent
            <select value={f.agent_id} onChange={(e) => set('agent_id', e.target.value)}>
              <option value="">Nobody yet</option>
              {(team ? agentChoices(team.agents, f.id && start.agent_id, start.agent) : []).map((a) => (
                <option key={a.id} value={a.id}>
                  {a.name}
                </option>
              ))}
            </select>
          </label>
          <label className={s.wide}>
            Note
            <textarea rows={2} maxLength={2000} value={f.note} onChange={(e) => set('note', e.target.value)} />
          </label>
        </div>
        <fieldset className={s.fieldset} style={{ marginTop: 'var(--s-4)' }}>
          <legend>Types of property</legend>
          <div className={s.row}>
            {Object.entries(TYPES).map(([k, v]) => (
              <label key={k} className={s.check}>
                <input
                  type="checkbox"
                  checked={f.types.includes(k)}
                  onChange={(e) =>
                    set('types', e.target.checked ? [...f.types, k] : f.types.filter((t: string) => t !== k))
                  }
                />{' '}
                {v}
              </label>
            ))}
          </div>
        </fieldset>
        <label className={s.check}>
          <input type="checkbox" checked={f.active} onChange={(e) => set('active', e.target.checked)} /> Looking now
        </label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button type="button" onClick={onClose}>
            Cancel
          </button>
          <button className="primary" disabled={busy}>
            {busy ? 'Saving…' : 'Save'}
          </button>
        </div>
      </form>
    </Modal>
  );
}
