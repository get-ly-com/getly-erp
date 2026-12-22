import { FormEvent, ReactNode, useState } from 'react';
import { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import MediaPicker from '@/components/MediaPicker';
import { PersonField, agentChoices, crm, styles as s, usePeople } from '@/components/property/kit';
import { FURNISHING, TYPES, toWords } from '@/lib/property';
import useSubmit from '@/lib/useSubmit';

const TEXT = [
  'title',
  'headline',
  'description',
  'price',
  'bedrooms',
  'bathrooms',
  'parking',
  'area_sqm',
  'plot_sqm',
  'year_built',
  'floor',
  'furnishing',
  'tenure',
  'service_charge',
  'ready_on',
  'address',
  'area',
  'city',
  'country',
  'film_url',
  'tour_url',
  'permit_number',
  'permit_ends',
  'mandate_ends',
  'commission_percent',
  'owner_contact_id',
  'agent_id',
  'unit_id',
  'private_note',
] as const;

type Form = Record<string, any>;
const start = (l: any, me: string): Form => ({
  ...Object.fromEntries(TEXT.map((k) => [k, l?.[k] ?? ''])),
  agent_id: l ? l.agent_id || '' : me,
  kind: l?.kind || 'sale',
  property_type: l?.property_type || 'apartment',
  rent_period: l?.rent_period || 'year',
  mandate: l?.mandate || 'open',
  is_private: Boolean(l?.is_private),
  price_on_request: Boolean(l?.price_on_request),
  photos: l?.photos || [],
  floor_plans: l?.floor_plans || [],
  features: (l?.features || []).join(', '),
});

export default function ListingForm({
  listing,
  options,
  onSaved,
  onCancel,
}: {
  listing?: any;
  options: { agents: { id: string; name: string }[]; units: { id: string; name: string }[]; currency: string };
  onSaved: (id: string) => void;
  onCancel: () => void;
}) {
  const account = useAccount();
  const people = usePeople();
  const [f, setF] = useState<Form>(() => start(listing, account?.me.user.id || ''));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: unknown) => setF((x) => ({ ...x, [k]: v }));
  const input = (k: string, label: string, props: Record<string, any> = {}) => (
    <label key={k}>
      {label}
      <input value={f[k]} onChange={(e) => set(k, e.target.value)} {...props} />
    </label>
  );
  const number = (k: string, label: string, props: Record<string, any> = {}) =>
    input(k, label, { type: 'number', min: 0, step: 'any', inputMode: 'decimal', ...props });
  const pick = (k: string, label: string, list: [string, string][]) => (
    <label key={k}>
      {label}
      <select value={f[k]} onChange={(e) => set(k, e.target.value)}>
        {list.map(([v, t]) => (
          <option key={v} value={v}>
            {t}
          </option>
        ))}
      </select>
    </label>
  );
  const part = (title: string, children: ReactNode) => (
    <fieldset className={s.fieldset}>
      <legend>{title}</legend>
      <div className="form-grid">{children}</div>
    </fieldset>
  );

  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      setError('');
      try {
        onSaved(
          await crm<string>('save_property_listing', {
            p_id: listing?.id || null,
            p_data: { ...f, features: toWords(f.features) },
          }),
        );
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <form className="card" onSubmit={save}>
      {part(
        'The property',
        <>
          <div className={s.wide}>
            {input('title', 'Name', { required: true, maxLength: 120, placeholder: 'Seafront villa, Palm Jumeirah' })}
          </div>
          {pick('kind', 'For', [
            ['sale', 'Sale'],
            ['rent', 'Rent'],
          ])}
          {pick('property_type', 'Type', Object.entries(TYPES))}
          {number('bedrooms', 'Bedrooms (0 for a studio)', { step: 1, max: 99 })}
          {number('bathrooms', 'Bathrooms', { step: 0.5, max: 99 })}
          {number('parking', 'Parking spaces', { step: 1 })}
          {number('area_sqm', 'Inside area (m²)')}
          {number('plot_sqm', 'Plot (m²)')}
          {input('floor', 'Floor', { maxLength: 40, placeholder: '42 of 60' })}
          {number('year_built', 'Year built', { step: 1 })}
          {pick('furnishing', 'Furnishing', [['', 'Not said'], ...Object.entries(FURNISHING)])}
          {input('tenure', 'Tenure', { maxLength: 60, placeholder: 'Freehold' })}
          {input('ready_on', 'Ready from', { type: 'date' })}
        </>,
      )}
      {part(
        'Price',
        <>
          {number('price', `${f.kind === 'rent' ? 'Rent' : 'Asking price'} (${options.currency})`)}
          {f.kind === 'rent' &&
            pick('rent_period', 'Paid per', [
              ['year', 'Year'],
              ['month', 'Month'],
              ['week', 'Week'],
              ['night', 'Night'],
            ])}
          {number('service_charge', `Service charge a year (${options.currency})`)}
          <label className={s.check}>
            <input
              type="checkbox"
              checked={f.price_on_request}
              onChange={(e) => set('price_on_request', e.target.checked)}
            />{' '}
            Show “Price on request” to the public
          </label>
        </>,
      )}
      {part(
        'Where it is',
        <>
          {input('address', 'Full address (only your team sees this)', { maxLength: 300 })}
          {input('area', 'Area', { maxLength: 100, placeholder: 'Palm Jumeirah' })}
          {input('city', 'City', { maxLength: 100 })}
          {input('country', 'Country', { maxLength: 60 })}
        </>,
      )}
      {part(
        'Photos and words',
        <>
          <div className={s.wide}>
            <MediaPicker
              tenantId={account?.tenantId || ''}
              value={f.photos}
              onChange={(v) => set('photos', v)}
              max={40}
              folder="property"
            />
          </div>
          <div className={s.wide}>
            {input('headline', 'One line that sums it up', {
              maxLength: 200,
              placeholder: 'Six bedrooms on 40 metres of private beach',
            })}
          </div>
          <label className={s.wide}>
            Description
            <textarea
              rows={8}
              maxLength={8000}
              value={f.description}
              onChange={(e) => set('description', e.target.value)}
            />
          </label>
          <label className={s.wide}>
            Features, separated by commas
            <textarea
              rows={2}
              value={f.features}
              onChange={(e) => set('features', e.target.value)}
              placeholder="Private beach, Pool, Lift, Staff rooms"
            />
          </label>
          {input('film_url', 'Film link', { type: 'url', placeholder: 'https://vimeo.com/…' })}
          {input('tour_url', 'Virtual tour link', { type: 'url', placeholder: 'https://my.matterport.com/show/?m=…' })}
          <div className={s.wide}>
            <p className="small">Floor plans</p>
            <MediaPicker
              tenantId={account?.tenantId || ''}
              value={f.floor_plans}
              onChange={(v) => set('floor_plans', v)}
              max={10}
              folder="property"
            />
          </div>
        </>,
      )}
      {part(
        'Owner and agreement',
        <>
          <PersonField
            label="Owner"
            value={f.owner_contact_id}
            onChange={(v) => set('owner_contact_id', v)}
            people={people}
            known={listing?.owner}
          />
          {pick('agent_id', 'Agent', [
            ['', 'Nobody yet'],
            ...agentChoices(options.agents, listing?.agent_id, listing?.agent).map((a): [string, string] => [
              a.id,
              a.name,
            ]),
          ])}
          {pick('mandate', 'Agreement with the owner', [
            ['open', 'Open: others can sell it too'],
            ['exclusive', 'Exclusive to us'],
          ])}
          {input('mandate_ends', 'Agreement ends', { type: 'date' })}
          {number('commission_percent', 'Commission (%)', { max: 100 })}
          {input('permit_number', 'Advertising permit number', { maxLength: 80 })}
          {input('permit_ends', 'Permit ends', { type: 'date' })}
          {options.units.length > 0 &&
            pick('unit_id', 'Same unit in Accounting', [
              ['', 'None'],
              ...options.units.map((u): [string, string] => [u.id, u.name]),
            ])}
          <label className={s.wide}>
            Private note (only your team sees this)
            <textarea
              rows={3}
              maxLength={4000}
              value={f.private_note}
              onChange={(e) => set('private_note', e.target.value)}
            />
          </label>
          <label className={`${s.check} ${s.wide}`}>
            <input type="checkbox" checked={f.is_private} onChange={(e) => set('is_private', e.target.checked)} />{' '}
            Off-market: keep it off the website. Share it only in a private collection.
          </label>
        </>,
      )}
      {error && <ErrorNotice message={error} />}
      <div className="form-actions">
        <button type="button" onClick={onCancel}>
          Cancel
        </button>
        <button className="primary" disabled={busy}>
          {busy ? 'Saving…' : listing ? 'Save changes' : 'Save as draft'}
        </button>
      </div>
    </form>
  );
}
