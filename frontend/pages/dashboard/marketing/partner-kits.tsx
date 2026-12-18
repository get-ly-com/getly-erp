import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import MarketingNav from '@/components/MarketingNav';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Stat from '@/components/ui/Stat';
import { rpc } from '@/lib/db';
import { dayText } from '@/lib/marketing';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';

// Partner campaigns (8614). A brand shares approved email kits with companies in its company group. Each partner
// copies a kit into its own campaigns as a draft and sends it to its own customers. The main message stays locked;
// the brand only sees counts per partner, never the partner's contacts.

export default function PartnerKitsPage() {
  return <AppShell><PartnerKitsApp /></AppShell>;
}

type Field = 'greeting' | 'partner_name' | 'phone' | 'address' | 'offer';
const FIELDS: { key: Field; label: string; hint: string }[] = [
  { key: 'greeting', label: 'Greeting', hint: 'Hi {{first_name}},' },
  { key: 'offer', label: 'Offer line', hint: '10% off this week in store' },
  { key: 'partner_name', label: 'Partner name', hint: 'Your shop name' },
  { key: 'phone', label: 'Phone', hint: '+971 4 000 0000' },
  { key: 'address', label: 'Address', hint: 'Shop 4, Main Street' }
];
const fieldLabel = (f: string) => FIELDS.find((x) => x.key === f)?.label || f;

type PartnerRow = { tenant_id: string; name: string; drafts: number; launched: number; sent: number; opened: number; clicked: number };
type BrandKit = {
  id: string; name: string; note: string | null; subject: string | null; editable_fields: Field[]; partner_tenants: string[];
  starts_on: string; ends_on: string | null; status: 'active' | 'withdrawn'; created_at: string; partners: PartnerRow[];
};
type BrandData = { can_manage: boolean; linked: { id: string; name: string }[]; campaigns: { id: string; name: string }[]; kits: BrandKit[] };
type Block = { type: string; text?: string; label?: string };
type OfferedKit = { id: string; brand: string; name: string; note: string | null; subject: string | null; blocks: Block[]; editable_fields: Field[]; ends_on: string | null; used: number };
type Use = { id: string; kit: string; brand: string; campaign_id: string | null; campaign_status: string | null; created_at: string };
type PartnerData = { can_manage: boolean; kits: OfferedKit[]; uses: Use[] };

type PublishDraft = { campaign: string; name: string; note: string; editable: Field[]; partners: string[]; starts_on: string; ends_on: string };
const today = () => new Date().toISOString().slice(0, 10);
const pct = (n: number, d: number) => (d ? `${Math.round((100 * n) / d)}%` : '-');
const toggle = <T,>(list: T[], v: T) => (list.includes(v) ? list.filter((x) => x !== v) : [...list, v]);

function PartnerKitsApp() {
  const [tab, setTab] = useState<'brand' | 'partner'>('brand');
  return (
    <div className="stack">
      <MarketingNav />
      <PageHead title="Partner campaigns" line="Share approved email kits with the companies in your group. They send them to their own customers under their own name." />
      <div className={m.tabsRow} role="tablist" aria-label="Partner campaigns">
        <button role="tab" aria-selected={tab === 'brand'} className={tab === 'brand' ? '' : 'ghost'} onClick={() => setTab('brand')}>Kits you share</button>
        <button role="tab" aria-selected={tab === 'partner'} className={tab === 'partner' ? '' : 'ghost'} onClick={() => setTab('partner')}>Kits from your brands</button>
      </div>
      {tab === 'brand' ? <BrandTab /> : <PartnerTab />}
    </div>
  );
}

function BrandTab() {
  const [data, setData] = useState<BrandData | null>(null);
  const [error, setError] = useState('');
  const [draft, setDraft] = useState<PublishDraft | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<BrandData>('marketing', 'kit_brand_overview')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const publish = (e: FormEvent) => {
    e.preventDefault();
    if (!draft) return;
    if (!draft.partners.length) { toast.error('Choose at least one partner company'); return; }
    run(async () => {
      try {
        await rpc('marketing', 'kit_publish', {
          p_campaign: draft.campaign,
          p_data: { name: draft.name, note: draft.note, editable_fields: draft.editable, partners: draft.partners, starts_on: draft.starts_on, ends_on: draft.ends_on || null }
        });
        toast.success('Kit shared');
        setDraft(null);
        await load();
      } catch (err: any) { toast.error('Couldn’t share the kit', { detail: err.message }); }
    });
  };

  const withdraw = async (k: BrandKit) => {
    if (!(await confirmDialog(`Withdraw ${k.name}? Partners can’t start new drafts from it. Drafts they already made stay theirs.`, { confirmLabel: 'Withdraw kit' }))) return;
    run(async () => {
      try { await rpc('marketing', 'kit_withdraw', { p_id: k.id }); toast.success('Kit withdrawn'); await load(); }
      catch (err: any) { toast.error('Couldn’t withdraw it', { detail: err.message }); }
    });
  };

  if (error) return <ErrorNotice title="Kits didn’t load" message={error} onRetry={load} />;
  if (!data) return <div aria-busy="true"><SkeletonStats count={4} /><SkeletonTable rows={4} columns={5} /></div>;

  const active = data.kits.filter((k) => k.status === 'active').length;
  const all = data.kits.flatMap((k) => k.partners);
  const sent = all.reduce((s, p) => s + p.sent, 0);
  const opened = all.reduce((s, p) => s + p.opened, 0);
  const clicked = all.reduce((s, p) => s + p.clicked, 0);
  const noGroup = data.linked.length === 0;

  return (
    <>
      <div className="stats">
        <Stat label="Active kits" value={String(active)} note={`${data.linked.length} partner compan${data.linked.length === 1 ? 'y' : 'ies'} in your group`} />
        <Stat label="Sent by partners" value={sent.toLocaleString()} />
        <Stat label="Opened" value={pct(opened, sent)} note={`${opened.toLocaleString()} people`} />
        <Stat label="Clicked" value={pct(clicked, sent)} note={`${clicked.toLocaleString()} people`} />
      </div>

      <section className="card">
        <div className="row-between">
          <h3 className={m.title}>Kits you share</h3>
          {data.can_manage && !noGroup && (
            <button onClick={() => setDraft({ campaign: data.campaigns[0]?.id || '', name: '', note: '', editable: ['greeting', 'partner_name', 'phone', 'address'], partners: data.linked.map((l) => l.id), starts_on: today(), ends_on: '' })}
              disabled={!data.campaigns.length}>Share a campaign</button>
          )}
        </div>
        {noGroup ? (
          <EmptyState compact icon="users" title="No partner companies yet"
            line="Partners are the other companies in your company group. Invite them from the group screen in Accounting, then share kits here." />
        ) : data.kits.length === 0 ? (
          <EmptyState compact icon="mail" title="No kits shared yet" line="Pick one of your email campaigns and share it. Partners can only change the fields you allow." />
        ) : (
          data.kits.map((k) => (
            <div key={k.id} className="stack" style={{ marginBottom: 'var(--s-4)' }}>
              <div className="row-between">
                <div>
                  <strong>{k.name}</strong> <span className={`badge ${k.status === 'active' ? 'paid' : 'cancelled'}`}>{k.status === 'active' ? 'Active' : 'Withdrawn'}</span>
                  <div className="muted small">
                    {k.subject ? `Subject: ${k.subject} · ` : ''}From {dayText(k.starts_on)}{k.ends_on ? ` to ${dayText(k.ends_on)}` : ''}
                    {' · '}Partners can change: {k.editable_fields.length ? k.editable_fields.map(fieldLabel).join(', ') : 'nothing'}
                  </div>
                </div>
                {data.can_manage && k.status === 'active' && <button className="ghost small" disabled={busy} onClick={() => withdraw(k)}>Withdraw</button>}
              </div>
              <div className="table-wrap"><table>
                <caption className="sr-only">Results by partner for {k.name}</caption>
                <thead><tr><th scope="col">Partner</th><th scope="col" className="num">Drafts</th><th scope="col" className="num">Sent</th>
                  <th scope="col" className="num">Opened</th><th scope="col" className="num">Clicked</th></tr></thead>
                <tbody>{k.partners.map((p) => (
                  <tr key={p.tenant_id}>
                    <td>{p.name}{p.launched ? '' : <span className="muted small"> · not sent yet</span>}</td>
                    <td className="num">{p.drafts}</td>
                    <td className="num">{p.sent}</td>
                    <td className="num">{p.opened} <span className="muted small">{pct(p.opened, p.sent)}</span></td>
                    <td className="num">{p.clicked} <span className="muted small">{pct(p.clicked, p.sent)}</span></td>
                  </tr>
                ))}</tbody>
              </table></div>
            </div>
          ))
        )}
        <p className="muted small">You see counts only. Your partners’ customer lists stay private to them.</p>
      </section>

      {draft && (
        <Modal title="Share a campaign" onClose={() => setDraft(null)}>
          <form onSubmit={publish} className={m.fields}>
            <div className="form-grid">
              <label>Campaign
                <select required value={draft.campaign} onChange={(e) => setDraft({ ...draft, campaign: e.target.value })}>
                  {data.campaigns.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
                </select>
              </label>
              <label>Kit name<input maxLength={150} value={draft.name} placeholder="Same as the campaign" onChange={(e) => setDraft({ ...draft, name: e.target.value })} /></label>
              <label>From<input required type="date" value={draft.starts_on} onChange={(e) => setDraft({ ...draft, starts_on: e.target.value })} /></label>
              <label>Until<input type="date" value={draft.ends_on} min={draft.starts_on} onChange={(e) => setDraft({ ...draft, ends_on: e.target.value })} /></label>
            </div>
            <label>Note for partners<input maxLength={500} value={draft.note} placeholder="Send before the end of the month" onChange={(e) => setDraft({ ...draft, note: e.target.value })} /></label>
            <fieldset>
              <legend>Partners can change</legend>
              {FIELDS.map((f) => (
                <label key={f.key} className={`check ${m.check}`}>
                  <input type="checkbox" checked={draft.editable.includes(f.key)} onChange={() => setDraft({ ...draft, editable: toggle(draft.editable, f.key) })} /> {f.label}
                </label>
              ))}
              <p className="muted small">The main message, subject and preview line are always locked.</p>
            </fieldset>
            <fieldset>
              <legend>Share with</legend>
              {data.linked.map((l) => (
                <label key={l.id} className={`check ${m.check}`}>
                  <input type="checkbox" checked={draft.partners.includes(l.id)} onChange={() => setDraft({ ...draft, partners: toggle(draft.partners, l.id) })} /> {l.name}
                </label>
              ))}
            </fieldset>
            <div className="form-actions">
              <button type="button" className="ghost" onClick={() => setDraft(null)}>Cancel</button>
              <button disabled={busy} aria-busy={busy || undefined}>{busy ? 'Sharing…' : 'Share kit'}</button>
            </div>
          </form>
        </Modal>
      )}
    </>
  );
}

function PartnerTab() {
  const router = useRouter();
  const [data, setData] = useState<PartnerData | null>(null);
  const [error, setError] = useState('');
  const [using, setUsing] = useState<OfferedKit | null>(null);
  const [values, setValues] = useState<Partial<Record<Field, string>>>({});
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<PartnerData>('marketing', 'kit_partner_list')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const use = (e: FormEvent) => {
    e.preventDefault();
    if (!using) return;
    run(async () => {
      try {
        const id = await rpc<string>('marketing', 'kit_use', { p_kit: using.id, p_values: values });
        toast.success('Draft made in your campaigns');
        setUsing(null);
        router.push(`/dashboard/marketing/campaign/${id}`);
      } catch (err: any) { toast.error('Couldn’t use the kit', { detail: err.message }); }
    });
  };

  if (error) return <ErrorNotice title="Kits didn’t load" message={error} onRetry={load} />;
  if (!data) return <div aria-busy="true"><SkeletonTable rows={4} columns={4} /></div>;

  return (
    <>
      <section className="card">
        <h3 className={m.title}>Kits from your brands</h3>
        {data.kits.length === 0 ? (
          <EmptyState compact icon="mail" title="No kits for you right now" line="When a company in your group shares a campaign kit with you, it shows here." />
        ) : (
          <div className="table-wrap"><table>
            <caption className="sr-only">Kits you can use</caption>
            <thead><tr><th scope="col">Kit</th><th scope="col">From</th><th scope="col">You can change</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>{data.kits.map((k) => (
              <tr key={k.id}>
                <td className="wrap"><strong>{k.name}</strong><div className="muted small">{k.subject || 'No subject'}{k.note ? ` · ${k.note}` : ''}{k.ends_on ? ` · until ${dayText(k.ends_on)}` : ''}</div></td>
                <td>{k.brand}</td>
                <td className="wrap">{k.editable_fields.length ? k.editable_fields.map(fieldLabel).join(', ') : 'Nothing'}</td>
                <td className="actions"><button className="small" onClick={() => { setValues({}); setUsing(k); }}>{k.used ? 'Use again' : 'Use this kit'}</button></td>
              </tr>
            ))}</tbody>
          </table></div>
        )}
      </section>

      <section className="card">
        <h3 className={m.title}>Your drafts from kits</h3>
        {data.uses.length === 0 ? (
          <p className="muted">None yet.</p>
        ) : (
          <ul className={m.attention}>
            {data.uses.map((u) => (
              <li key={u.id}>
                <span><strong>{u.kit}</strong> from {u.brand} · {u.campaign_status ? u.campaign_status : 'deleted'} · {dayText(u.created_at.slice(0, 10))}</span>
                {u.campaign_id && <Link href={`/dashboard/marketing/campaign/${u.campaign_id}`}>Open</Link>}
              </li>
            ))}
          </ul>
        )}
        <p className="muted small">Kit drafts go to your own contacts, with your own limits and unsubscribe rules. The brand sees only counts.</p>
      </section>

      {using && (
        <Modal title={`Use ${using.name}`} onClose={() => setUsing(null)}>
          <form onSubmit={use} className={m.fields}>
            <p className="muted small">From {using.brand}. The main message is locked. Fill in your parts, then pick who gets it in the draft.</p>
            <div className={m.textPreview}>
              {using.blocks.map((b, i) => <div key={i}>{b.type === 'button' ? `[${b.label}]` : b.type === 'divider' ? '---' : b.text}</div>)}
            </div>
            {using.editable_fields.length > 0 && (
              <div className="form-grid">
                {FIELDS.filter((f) => using.editable_fields.includes(f.key)).map((f) => (
                  <label key={f.key}>{f.label}
                    <input maxLength={500} value={values[f.key] || ''} placeholder={f.hint} onChange={(e) => setValues({ ...values, [f.key]: e.target.value })} />
                  </label>
                ))}
              </div>
            )}
            <div className="form-actions">
              <button type="button" className="ghost" onClick={() => setUsing(null)}>Cancel</button>
              <button disabled={busy} aria-busy={busy || undefined}>{busy ? 'Making…' : 'Make my draft'}</button>
            </div>
          </form>
        </Modal>
      )}
    </>
  );
}
