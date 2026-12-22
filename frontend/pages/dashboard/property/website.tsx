import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import MediaPicker from '@/components/MediaPicker';
import PropertyNav, { crm, styles as s } from '@/components/property/kit';
import { useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import useSubmit from '@/lib/useSubmit';

export default function WebsitePage() {
  return (
    <AppShell>
      <Website />
    </AppShell>
  );
}

const KEYS = ['slug', 'name', 'strapline', 'intro', 'hero_url', 'email', 'phone', 'whatsapp'] as const;
const slugOf = (name: string) =>
  name
    .toLowerCase()
    .normalize('NFKD')
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '')
    .slice(0, 40)
    .replace(/-+$/, '');

function Website() {
  const account = useAccount();
  const { data, error, reload } = useRpc<any>('crm', 'get_property_site');
  const [f, setF] = useState<Record<string, any> | null>(null);
  const [origin, setOrigin] = useState('');
  const [failed, setFailed] = useState('');
  const { busy, run } = useSubmit();
  useEffect(() => setOrigin(window.location.origin), []);
  useEffect(() => {
    if (data)
      setF({
        ...Object.fromEntries(KEYS.map((k) => [k, data[k] ?? ''])),
        slug: data.slug || slugOf(data.company || ''),
        name: data.name || data.company || '',
        enabled: data.enabled,
        require_permit: data.require_permit,
      });
  }, [data]);
  if (!data || !f)
    return (
      <div className="stack">
        <PropertyNav />
        {error ? (
          <ErrorNotice title="Website settings didn’t load" message={error} onRetry={reload} />
        ) : (
          <SkeletonTable rows={5} columns={2} />
        )}
      </div>
    );
  const set = (k: string, v: unknown) => setF({ ...f, [k]: v });
  const manager = Boolean(account?.isManager);
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      setFailed('');
      try {
        await crm('save_property_site', { p_data: f });
        toast.success(f.enabled ? 'Saved. The website is on.' : 'Saved. The website is off.');
        await reload();
      } catch (err: any) {
        setFailed(err.message);
      }
    });
  };
  return (
    <div className="stack">
      <PageHead
        title="Property website"
        line="Your homes, on a page of your own. Enquiries arrive as leads for the agent."
      >
        {data.enabled && (
          <a className="button" href={`/homes/${data.slug}`} target="_blank" rel="noreferrer">
            Open website
          </a>
        )}
      </PageHead>
      <PropertyNav />
      {error && <ErrorNotice message={error} onRetry={reload} />}
      <div className={s.columns}>
        <form className="card" onSubmit={save}>
          <fieldset className={s.fieldset} disabled={!manager}>
            <legend>What visitors see</legend>
            <div className="form-grid">
              <label>
                Name
                <input value={f.name} maxLength={120} onChange={(e) => set('name', e.target.value)} />
              </label>
              <label>
                Web address
                <input value={f.slug} maxLength={40} onChange={(e) => set('slug', e.target.value.toLowerCase())} />
                <span className="muted small">
                  {origin}/homes/{f.slug || 'your-name'}
                </span>
              </label>
              <label className={s.wide}>
                One line under the name
                <input
                  value={f.strapline}
                  maxLength={160}
                  onChange={(e) => set('strapline', e.target.value)}
                  placeholder="Waterfront homes in Dubai since 2009"
                />
              </label>
              <label className={s.wide}>
                About you
                <textarea rows={5} maxLength={2000} value={f.intro} onChange={(e) => set('intro', e.target.value)} />
              </label>
              <div className={s.wide}>
                <p className="small">Front photo. Without one, your highest-priced home is used.</p>
                <MediaPicker
                  tenantId={account?.tenantId || ''}
                  value={f.hero_url ? [f.hero_url] : []}
                  onChange={(v) => set('hero_url', v[0] || '')}
                  max={1}
                  folder="property"
                />
              </div>
              <label>
                Email
                <input type="email" maxLength={254} value={f.email} onChange={(e) => set('email', e.target.value)} />
              </label>
              <label>
                Phone
                <input type="tel" maxLength={40} value={f.phone} onChange={(e) => set('phone', e.target.value)} />
              </label>
              <label>
                WhatsApp number, with country code
                <input
                  type="tel"
                  maxLength={40}
                  value={f.whatsapp}
                  onChange={(e) => set('whatsapp', e.target.value)}
                  placeholder="+971 50 000 0000"
                />
              </label>
            </div>
            <label className={s.check}>
              <input
                type="checkbox"
                checked={f.require_permit}
                onChange={(e) => set('require_permit', e.target.checked)}
              />{' '}
              Hold back any home without a valid advertising permit
            </label>
            <label className={s.check}>
              <input type="checkbox" checked={f.enabled} onChange={(e) => set('enabled', e.target.checked)} /> Website
              is on
            </label>
          </fieldset>
          {failed && <ErrorNotice message={failed} />}
          {manager ? (
            <div className="form-actions">
              <button className="primary" disabled={busy}>
                {busy ? 'Saving…' : 'Save'}
              </button>
            </div>
          ) : (
            <p className="muted">Only an owner or admin can change this.</p>
          )}
        </form>
        <section className="card">
          <h2>
            {data.shown} home{data.shown === 1 ? '' : 's'} ready for the website
          </h2>
          <p className="muted small">Off-market homes, drafts, addresses, owners and private notes never appear.</p>
          {data.held_back.length > 0 && (
            <>
              <h3>Held back</h3>
              <ul className={s.list}>
                {data.held_back.map((h: any) => (
                  <li key={h.id}>
                    <div className={s.grow}>
                      <Link href={`/dashboard/property/listings/${h.id}`}>{h.title}</Link>
                      <span className={s.todo}>{h.why}</span>
                    </div>
                  </li>
                ))}
              </ul>
            </>
          )}
        </section>
      </div>
    </div>
  );
}
