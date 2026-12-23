import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import PropertyNav, {
  PersonField,
  agentChoices,
  Photo,
  crm,
  localInput,
  styles as s,
  usePeople,
} from '@/components/property/kit';
import { isoDate, useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { Card } from '@/lib/property';
import useSubmit from '@/lib/useSubmit';

export default function ViewingsPage() {
  return (
    <AppShell>
      <Viewings />
    </AppShell>
  );
}

type Viewing = {
  id: string;
  listing_id: string;
  number: number;
  title: string;
  photo: string | null;
  address: string;
  contact_id: string;
  name: string;
  phone: string | null;
  agent_id: string | null;
  agent: string | null;
  starts_at: string;
  minutes: number;
  status: string;
  note: string | null;
  interest: number | null;
  feedback: string | null;
  needs_feedback: boolean;
};
const SEEN: Record<string, [string, string]> = {
  booked: ['Booked', 'booked'],
  done: ['Done', 'done'],
  cancelled: ['Cancelled', 'cancelled'],
  no_show: ['Did not come', 'no_show'],
};
const INTEREST = ['', '1, not for them', '2, unlikely', '3, thinking about it', '4, keen', '5, ready to offer'];

function Viewings() {
  const router = useRouter();
  const account = useAccount();
  const { data, error, reload } = useRpc<{ viewings: Viewing[] }>('crm', 'property_viewings_overview');
  const [show, setShow] = useState<'next' | 'feedback' | 'past'>('next');
  const [form, setForm] = useState<any>(null);
  const [after, setAfter] = useState<Viewing | null>(null);
  const ask = router.query;
  useEffect(() => {
    if (router.isReady && (ask.listing || ask.contact)) {
      setForm({ listing_id: String(ask.listing || ''), contact_id: String(ask.contact || '') });
      router.replace('/dashboard/property/viewings', undefined, { shallow: true });
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [router.isReady, ask.listing, ask.contact]);
  const all = data?.viewings || [];
  const pick = {
    next: (v: Viewing) => v.status === 'booked' && !v.needs_feedback,
    feedback: (v: Viewing) => v.needs_feedback,
    past: (v: Viewing) => v.status !== 'booked',
  };
  const days = useMemo(() => {
    const list = all.filter(pick[show]);
    const map = new Map<string, Viewing[]>();
    (show === 'past' ? [...list].reverse() : list).forEach((v) => {
      const d = isoDate(new Date(v.starts_at));
      map.set(d, [...(map.get(d) || []), v]);
    });
    return [...map.entries()];
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [data, show]);
  const cancel = async (v: Viewing) => {
    try {
      await crm('record_property_viewing', { p_id: v.id, p_status: 'cancelled', p_interest: null, p_feedback: null });
      toast.success('Viewing cancelled');
      reload();
    } catch (err: any) {
      toast.error('Could not cancel it', { detail: err.message });
    }
  };
  if (!data)
    return (
      <div className="stack">
        <PropertyNav />
        {error ? (
          <ErrorNotice title="Viewings didn’t load" message={error} onRetry={reload} />
        ) : (
          <SkeletonTable rows={5} columns={4} />
        )}
      </div>
    );
  const n = (k: keyof typeof pick) => all.filter(pick[k]).length;
  return (
    <div className="stack">
      <PageHead title="Viewings" line="The diary, and what people said afterwards.">
        {account?.canEdit && (
          <button className="primary" onClick={() => setForm({})}>
            New viewing
          </button>
        )}
      </PageHead>
      <PropertyNav />
      {error && <ErrorNotice message={error} onRetry={reload} />}
      <Segmented
        label="Viewings"
        value={show}
        onChange={setShow}
        options={[
          { value: 'next', label: `Coming up ${n('next')}` },
          { value: 'feedback', label: `Needs feedback ${n('feedback')}` },
          { value: 'past', label: `Last 30 days ${n('past')}` },
        ]}
      />
      {days.length === 0 ? (
        <EmptyState
          icon="scheduler"
          title={
            show === 'next'
              ? 'No viewings booked'
              : show === 'feedback'
                ? 'Every viewing has feedback'
                : 'No past viewings'
          }
          line={show === 'next' ? 'Two viewings can’t clash for the same agent or property.' : undefined}
          action={
            show === 'next' && account?.canEdit ? { label: 'New viewing', onClick: () => setForm({}) } : undefined
          }
        />
      ) : (
        days.map(([day, list]) => (
          <section key={day} className="card">
            <h2 className={s.day}>
              {new Date(`${day}T12:00`).toLocaleDateString('en-GB', { weekday: 'long', day: 'numeric', month: 'long' })}
            </h2>
            <ul className={s.list}>
              {list.map((v) => (
                <li key={v.id}>
                  <strong>
                    {new Date(v.starts_at).toLocaleTimeString('en-GB', { hour: '2-digit', minute: '2-digit' })}
                  </strong>
                  <span className={s.thumb}>
                    <Photo src={v.photo} />
                  </span>
                  <div className={s.grow}>
                    <strong>
                      <Link href={`/dashboard/property/listings/${v.listing_id}`}>{v.title}</Link>
                    </strong>
                    <span className="small">
                      <Link href={`/dashboard/crm/contact/${v.contact_id}`}>{v.name}</Link>
                      {v.phone ? (
                        <>
                          , <a href={`tel:${v.phone}`}>{v.phone}</a>
                        </>
                      ) : (
                        ''
                      )}
                    </span>
                    <span className="muted small">
                      {[v.address, `${v.minutes} min`, v.agent].filter(Boolean).join(' · ')}
                    </span>
                    {v.note && <span className="small">{v.note}</span>}
                    {v.feedback && <span className="small">“{v.feedback}”</span>}
                    {v.interest && <span className="muted small">Interest {INTEREST[v.interest]}</span>}
                  </div>
                  <div className={s.row}>
                    {v.status === 'booked' ? (
                      account?.canEdit && (
                        <>
                          {new Date(v.starts_at) <= new Date() && (
                            <button className="small primary" onClick={() => setAfter(v)}>
                              How did it go?
                            </button>
                          )}
                          <button
                            className="small"
                            onClick={() => setForm({ ...v, starts_at: localInput(v.starts_at) })}
                          >
                            Change
                          </button>
                          <button className="small" onClick={() => cancel(v)}>
                            Cancel
                          </button>
                        </>
                      )
                    ) : (
                      <span className={`badge ${SEEN[v.status][1]}`}>{SEEN[v.status][0]}</span>
                    )}
                  </div>
                </li>
              ))}
            </ul>
          </section>
        ))
      )}
      {form && (
        <ViewingForm
          start={form}
          onClose={() => setForm(null)}
          onSaved={() => {
            setForm(null);
            toast.success('Viewing saved');
            reload();
          }}
        />
      )}
      {after && (
        <After
          viewing={after}
          onClose={() => setAfter(null)}
          onSaved={() => {
            setAfter(null);
            toast.success('Feedback saved');
            reload();
          }}
        />
      )}
    </div>
  );
}

function ViewingForm({ start, onClose, onSaved }: { start: any; onClose: () => void; onSaved: () => void }) {
  const account = useAccount();
  const people = usePeople();
  const { data } = useRpc<{ listings: Card[]; agents: { id: string; name: string }[] }>(
    'crm',
    'property_listings_overview',
  );
  const [f, setF] = useState({
    listing_id: start.listing_id || '',
    contact_id: start.contact_id || '',
    agent_id: start.id ? start.agent_id || '' : account?.me.user.id || '',
    starts_at: start.starts_at || localInput(),
    minutes: String(start.minutes || 45),
    note: start.note || '',
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const homes = (data?.listings || []).filter(
    (l) => l.status === 'available' || l.status === 'under_offer' || l.id === f.listing_id,
  );
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      setError('');
      try {
        await crm('save_property_viewing', {
          p_id: start.id || null,
          p_data: { ...f, starts_at: new Date(f.starts_at).toISOString() },
        });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={start.id ? 'Change viewing' : 'New viewing'} onClose={onClose}>
      <form onSubmit={save} className="stack">
        <label>
          Property
          <select required value={f.listing_id} onChange={(e) => setF({ ...f, listing_id: e.target.value })}>
            <option value="">{data ? 'Choose a property' : 'Loading…'}</option>
            {homes.map((l) => (
              <option key={l.id} value={l.id}>
                {l.title} (ref {l.number})
              </option>
            ))}
          </select>
        </label>
        <PersonField
          label="Who is coming"
          required
          value={f.contact_id}
          onChange={(v) => setF({ ...f, contact_id: v })}
          people={people}
          known={start.name}
        />
        <div className="form-grid">
          <label>
            When
            <input
              type="datetime-local"
              required
              value={f.starts_at}
              onChange={(e) => setF({ ...f, starts_at: e.target.value })}
            />
          </label>
          <label>
            Minutes
            <input
              type="number"
              min={10}
              max={480}
              required
              value={f.minutes}
              onChange={(e) => setF({ ...f, minutes: e.target.value })}
            />
          </label>
          <label>
            Agent
            <select value={f.agent_id} onChange={(e) => setF({ ...f, agent_id: e.target.value })}>
              <option value="">Nobody yet</option>
              {(data ? agentChoices(data.agents, start.id && start.agent_id, start.agent) : []).map((a) => (
                <option key={a.id} value={a.id}>
                  {a.name}
                </option>
              ))}
            </select>
          </label>
        </div>
        <label>
          Note
          <textarea
            rows={2}
            maxLength={1000}
            value={f.note}
            onChange={(e) => setF({ ...f, note: e.target.value })}
            placeholder="Meet at the gatehouse, keys with security"
          />
        </label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button type="button" onClick={onClose}>
            Cancel
          </button>
          <button className="primary" disabled={busy}>
            {busy ? 'Saving…' : 'Save viewing'}
          </button>
        </div>
      </form>
    </Modal>
  );
}

function After({ viewing, onClose, onSaved }: { viewing: Viewing; onClose: () => void; onSaved: () => void }) {
  const [came, setCame] = useState(true);
  const [interest, setInterest] = useState('');
  const [feedback, setFeedback] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      setError('');
      try {
        await crm('record_property_viewing', {
          p_id: viewing.id,
          p_status: came ? 'done' : 'no_show',
          p_interest: came && interest ? Number(interest) : null,
          p_feedback: feedback || null,
        });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`${viewing.name} at ${viewing.title}`} onClose={onClose}>
      <form onSubmit={save} className="stack">
        <label>
          Did they come?
          <select value={came ? 'yes' : 'no'} onChange={(e) => setCame(e.target.value === 'yes')}>
            <option value="yes">Yes</option>
            <option value="no">No, they did not come</option>
          </select>
        </label>
        {came && (
          <label>
            How interested are they?
            <select value={interest} onChange={(e) => setInterest(e.target.value)}>
              <option value="">Not sure</option>
              {[1, 2, 3, 4, 5].map((i) => (
                <option key={i} value={i}>
                  {INTEREST[i]}
                </option>
              ))}
            </select>
          </label>
        )}
        <label>
          What did they say?
          <textarea
            rows={3}
            maxLength={2000}
            value={feedback}
            onChange={(e) => setFeedback(e.target.value)}
            placeholder="Loved the terrace, worried about the service charge"
          />
        </label>
        <p className="muted small">The words appear in the owner’s report without the person’s name.</p>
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
