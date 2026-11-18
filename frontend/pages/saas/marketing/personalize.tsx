import { FormEvent, useCallback, useEffect, useState } from 'react';
import { PageHead, Facts, rowOpener } from '@/components/AccountingKit';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import MarketingNav from '@/components/MarketingNav';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { downloadCsv } from '@/lib/csv';
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import { marketingPost } from '@/lib/marketingApi';
import { RFM_LABEL, dayText, pctText } from '@/lib/marketing';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';

// Personalize: one profile per person across web, email, SMS, WhatsApp, push and apps, and
// experiences that decide what each person sees on each channel. Segments export to ad platforms.

export default function Personalize() {
  return <AppShell><PersonalizeApp /></AppShell>;
}

const CHANNELS = [
  { key: 'web', label: 'Website', fields: ['headline', 'text', 'button', 'url'] },
  { key: 'email', label: 'Email', fields: ['headline', 'text', 'button', 'url'] },
  { key: 'sms', label: 'SMS', fields: ['text'] },
  { key: 'whatsapp', label: 'WhatsApp', fields: ['text'] },
  { key: 'push', label: 'Push', fields: ['headline', 'text', 'url'] },
  { key: 'app', label: 'In-app', fields: ['headline', 'text', 'button', 'url'] }
] as const;
const STAGES = [
  { key: 'new', label: 'New' }, { key: 'engaged', label: 'Engaged' },
  { key: 'lead', label: 'Lead' }, { key: 'customer', label: 'Customer' }, { key: 'dormant', label: 'Gone quiet' }
];
const FIELD_LABEL: Record<string, string> = { headline: 'Headline', text: 'Message', button: 'Button', url: 'Link (https://)' };
const stageLabel = (s: string) => STAGES.find((x) => x.key === s)?.label || s;
const channelLabel = (c: string) => CHANNELS.find((x) => x.key === c)?.label || c;

type Traits = {
  key: string; email: string | null; phone: string | null; name: string | null;
  emails_sent: number; emails_opened: number; emails_clicked: number; visits: number; forms: number;
  email_ok: boolean; sms_ok: boolean; whatsapp_ok: boolean;
  score: number; stage: string; channel: string; source: string | null; last_seen: string | null;
};
type AudienceRule = { stages?: string[]; channels?: string[]; sources?: string[]; min_score?: number; max_score?: number; rfm?: string[]; churn?: string; inactive_days?: number; last_event?: string };
type Experience = {
  id: string; name: string; status: 'draft' | 'live' | 'paused'; priority: number;
  audience: AudienceRule; content: Record<string, Record<string, string>>; impressions: number; conversions: number; updated_at: string;
};

function PersonalizeApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [tab, setTab] = useState<'experiences' | 'people' | 'ads'>('experiences');
  const [list, setList] = useState<Experience[] | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<Experience | 'new' | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setList(await rpc<Experience[]>('marketing', 'experience_list')); setError(''); }
    catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const setStatus = (e: Experience, status: Experience['status']) => run(async () => {
    try {
      await rpc('marketing', 'experience_status', { p_id: e.id, p_status: status });
      toast.success(status === 'live' ? 'Live' : status === 'paused' ? 'Paused' : 'Back to draft', { detail: e.name });
      load();
    } catch (err: any) { toast.error('Couldn’t change it', { detail: err.message }); }
  });
  const remove = (e: Experience) => run(async () => {
    if (!window.confirm(`Delete “${e.name}”? Its numbers go with it.`)) return;
    try { await rpc('marketing', 'experience_delete', { p_id: e.id }); toast.info('Deleted'); load(); }
    catch (err: any) { toast.error('Couldn’t delete it', { detail: err.message }); }
  });

  const head = (
    <PageHead title="Personalize" line="Every person gets one profile from their emails, visits, forms and messages. Experiences decide what each of them sees on the website, in email, SMS, WhatsApp, push and your app.">
      {canEdit && tab === 'experiences' && <button className="primary" onClick={() => setEditing('new')}>New experience</button>}
    </PageHead>
  );

  return (
    <div className="stack">
      <MarketingNav />
      {head}
      <nav className="subnav" aria-label="Personalize">
        <a href="#" className={tab === 'experiences' ? 'active' : ''} onClick={(e) => { e.preventDefault(); setTab('experiences'); }}>Experiences</a>
        <a href="#" className={tab === 'people' ? 'active' : ''} onClick={(e) => { e.preventDefault(); setTab('people'); }}>People</a>
        <a href="#" className={tab === 'ads' ? 'active' : ''} onClick={(e) => { e.preventDefault(); setTab('ads'); }}>Ad audiences</a>
      </nav>

      {tab === 'experiences' && (error ? (
        <div className="card"><EmptyState icon="error" title="Experiences didn’t load" line={error} action={{ label: 'Try again', onClick: load }} /></div>
      ) : !list ? <SkeletonTable rows={3} columns={5} /> : list.length === 0 ? (
        <div className="card"><EmptyState icon="inbox" title="No experiences yet" line="Make one to greet people who came from LinkedIn differently, win back people who went quiet, or push leads toward a demo."
          action={canEdit ? { label: 'New experience', onClick: () => setEditing('new') } : undefined} /></div>
      ) : (
        <div className="card table-wrap"><table>
          <thead><tr><th>Experience</th><th>Who</th><th>Channels</th><th>Shown</th><th>Clicked</th><th /></tr></thead>
          <tbody>{list.map((e) => (
            <tr key={e.id} {...rowOpener(() => canEdit && setEditing(e))} tabIndex={0}>
              <td><strong>{e.name}</strong><div className="muted small"><span className={`badge ${e.status === 'live' ? 'paid' : e.status === 'paused' ? 'cancelled' : 'draft'}`}>{e.status === 'live' ? 'Live' : e.status === 'paused' ? 'Paused' : 'Draft'}</span> · order {e.priority}</div></td>
              <td className="small">{audienceText(e.audience)}</td>
              <td className="small">{Object.keys(e.content).map(channelLabel).join(', ')}</td>
              <td>{e.impressions}</td>
              <td>{e.conversions} <span className="muted small">{pctText(e.conversions, e.impressions)}</span></td>
              <td className="row-actions" onClick={(ev) => ev.stopPropagation()}>
                {canEdit && (e.status === 'live'
                  ? <button className="small ghost" disabled={busy} onClick={() => setStatus(e, 'paused')}>Pause</button>
                  : <button className="small" disabled={busy} onClick={() => setStatus(e, 'live')}>Go live</button>)}
                {canEdit && <button className="small ghost" disabled={busy} onClick={() => remove(e)}>Delete</button>}
              </td>
            </tr>
          ))}</tbody>
        </table></div>
      ))}
      {tab === 'experiences' && (
        <p className={m.hint}>When someone fits more than one live experience, the lowest order number wins. In email, put {'{{offer_headline}}'}, {'{{offer_text}}'}, {'{{offer_button}}'} and {'{{offer_url}}'} in a campaign and each person gets their own. Landing pages swap the top banner by themselves.</p>
      )}

      {tab === 'people' && <People />}
      {tab === 'ads' && <AdAudiences />}

      {editing && <ExperienceModal experience={editing === 'new' ? null : editing} onClose={() => setEditing(null)} onDone={() => { setEditing(null); load(); }} />}
    </div>
  );
}

function audienceText(a: AudienceRule) {
  const parts: string[] = [];
  if (a.stages?.length) parts.push(a.stages.map(stageLabel).join(' or '));
  if (a.sources?.length) parts.push(`from ${a.sources.join(', ')}`);
  if (a.channels?.length) parts.push(`prefers ${a.channels.map(channelLabel).join(' or ')}`);
  if (a.rfm?.length) parts.push(a.rfm.map((r) => RFM_LABEL[r] || r).join(' or '));
  if (a.churn) parts.push(`${a.churn} churn risk`);
  if (a.inactive_days) parts.push(`quiet ${a.inactive_days}+ days`);
  if (a.last_event) parts.push(`last did ${a.last_event}`);
  if (a.min_score || (a.max_score != null && a.max_score < 100)) parts.push(`score ${a.min_score || 0}–${a.max_score ?? 100}`);
  return parts.length ? parts.join(', ') : 'Everyone';
}

function AudienceFields({ value, onChange }: { value: AudienceRule; onChange: (v: AudienceRule) => void }) {
  const [ask, setAsk] = useState('');
  const [thinking, setThinking] = useState(false);
  const draft = async () => {
    setThinking(true);
    try {
      const out = await marketingPost<{ audience: AudienceRule }>('/api/marketing/assistant', { kind: 'segment', prompt: ask });
      onChange(out.audience); toast.success('Segment drafted', { detail: audienceText(out.audience) });
    } catch (err: any) { toast.error('Couldn’t draft it', { detail: err.message }); }
    setThinking(false);
  };
  const toggle = (key: 'stages' | 'channels' | 'rfm', item: string) => {
    const cur = value[key] || [];
    onChange({ ...value, [key]: cur.includes(item) ? cur.filter((x) => x !== item) : [...cur, item] });
  };
  return (
    <>
      <div className={m.row}>
        <input className={m.grow} aria-label="Describe the segment" value={ask} onChange={(e) => setAsk(e.target.value)} placeholder="Describe it: loyal customers from Instagram who went quiet" />
        <button type="button" className="small" disabled={thinking || ask.trim().length < 4} onClick={draft}>{thinking ? 'Thinking…' : 'Draft with AI'}</button>
      </div>
      <div><div className="stat-label">Stage (none ticked means everyone)</div>
        <div className={m.row}>{STAGES.map((s) => (
          <label key={s.key} className={m.check}><input type="checkbox" checked={!!value.stages?.includes(s.key)} onChange={() => toggle('stages', s.key)} />{s.label}</label>
        ))}</div></div>
      <div><div className="stat-label">Best channel for them</div>
        <div className={m.row}>{CHANNELS.slice(0, 4).map((c) => (
          <label key={c.key} className={m.check}><input type="checkbox" checked={!!value.channels?.includes(c.key)} onChange={() => toggle('channels', c.key)} />{c.label}</label>
        ))}</div></div>
      <div><div className="stat-label">RFM group (customers, from invoices)</div>
        <div className={m.row}>{Object.entries(RFM_LABEL).map(([k, v]) => (
          <label key={k} className={m.check}><input type="checkbox" checked={!!value.rfm?.includes(k)} onChange={() => toggle('rfm', k)} />{v}</label>
        ))}</div></div>
      <div className={m.row}>
        <label className={m.grow}>Churn risk<select value={value.churn || ''} onChange={(e) => onChange({ ...value, churn: e.target.value || undefined })}>
          <option value="">Any</option><option value="high">High</option><option value="medium">Medium</option><option value="low">Low</option></select></label>
        <label className={m.grow}>Quiet for (days)<input type="number" min={0} value={value.inactive_days || 0} onChange={(e) => onChange({ ...value, inactive_days: Number(e.target.value) || undefined })} /></label>
        <label className={m.grow}>Last thing they did<input value={value.last_event || ''} placeholder="cart_abandoned" onChange={(e) => onChange({ ...value, last_event: e.target.value || undefined })} /></label>
      </div>
      <label>Came from (utm_source, comma separated)<input value={(value.sources || []).join(', ')} placeholder="linkedin, google, newsletter"
        onChange={(e) => onChange({ ...value, sources: e.target.value.split(',').map((s) => s.trim().toLowerCase()).filter(Boolean) })} /></label>
      <div className={m.row}>
        <label className={m.grow}>Score from<input type="number" min={0} max={100} value={value.min_score ?? 0} onChange={(e) => onChange({ ...value, min_score: Number(e.target.value) })} /></label>
        <label className={m.grow}>to<input type="number" min={0} max={100} value={value.max_score ?? 100} onChange={(e) => onChange({ ...value, max_score: Number(e.target.value) })} /></label>
      </div>
    </>
  );
}

function ExperienceModal({ experience, onClose, onDone }: { experience: Experience | null; onClose: () => void; onDone: () => void }) {
  const [name, setName] = useState(experience?.name || '');
  const [priority, setPriority] = useState(experience?.priority ?? 100);
  const [audience, setAudience] = useState<AudienceRule>(experience?.audience || {});
  const [content, setContent] = useState<Record<string, Record<string, string>>>(experience?.content || { web: {} });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const toggleChannel = (key: string) => {
    const next = { ...content };
    if (next[key]) delete next[key]; else next[key] = {};
    setContent(next);
  };
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('marketing', 'experience_save', { p_id: experience?.id || null, p_data: { name, priority, audience, content } });
        toast.success('Saved', { detail: experience?.status === 'live' ? 'Already live, so it applies now.' : 'Press Go live when it’s ready.' });
        onDone();
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={experience ? 'Edit experience' : 'New experience'} onClose={onClose}>
      <form onSubmit={submit} className={m.fields}>
        <div className={m.row}>
          <label className={m.grow}>Name<input value={name} onChange={(e) => setName(e.target.value)} placeholder="Win back people who went quiet" required maxLength={120} /></label>
          <label style={{ width: 110 }}>Order<input type="number" value={priority} onChange={(e) => setPriority(Number(e.target.value))} /></label>
        </div>
        <fieldset className={m.fields}><legend className="stat-label">Who sees it</legend><AudienceFields value={audience} onChange={setAudience} /></fieldset>
        <fieldset className={m.fields}><legend className="stat-label">What they see</legend>
          <div className={m.row}>{CHANNELS.map((c) => (
            <label key={c.key} className={m.check}><input type="checkbox" checked={!!content[c.key]} onChange={() => toggleChannel(c.key)} />{c.label}</label>
          ))}</div>
          {CHANNELS.filter((c) => content[c.key]).map((c) => (
            <div key={c.key} className={m.block}>
              <div className={m.blockHead}><strong>{c.label}</strong></div>
              {c.fields.map((f) => (
                <label key={f}>{FIELD_LABEL[f]}
                  {f === 'text'
                    ? <textarea rows={2} value={content[c.key][f] || ''} onChange={(e) => setContent({ ...content, [c.key]: { ...content[c.key], [f]: e.target.value } })} />
                    : <input value={content[c.key][f] || ''} type={f === 'url' ? 'url' : 'text'} onChange={(e) => setContent({ ...content, [c.key]: { ...content[c.key], [f]: e.target.value } })} />}
                </label>
              ))}
            </div>
          ))}
        </fieldset>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button className="primary" disabled={busy}>Save</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function People() {
  const [search, setSearch] = useState('');
  const [rows, setRows] = useState<Traits[] | null>(null);
  const [error, setError] = useState('');
  const [peek, setPeek] = useState<{ profile: Traits; channels: Record<string, { name: string; content: Record<string, string> } | null> } | null>(null);

  useEffect(() => {
    const timer = setTimeout(async () => {
      try { setRows(await rpc<Traits[]>('marketing', 'profiles', { p_search: search })); setError(''); }
      catch (err: any) { setError(err.message); }
    }, 250);
    return () => clearTimeout(timer);
  }, [search]);

  const [recs, setRecs] = useState<{ product: string; reason: string }[]>([]);
  const open = async (key: string) => {
    rpc('marketing', 'recommend', { p_key: key }).then(setRecs, () => setRecs([]));
    try { setPeek(await rpc('marketing', 'profile', { p_key: key })); }
    catch (err: any) { toast.error('Couldn’t open the profile', { detail: err.message }); }
  };

  if (error) return <div className="card"><EmptyState icon="error" title="People didn’t load" line={error} /></div>;
  return (
    <>
      <div className="report-filters"><input aria-label="Search" placeholder="Search by email, phone or visitor" value={search} onChange={(e) => setSearch(e.target.value)} style={{ maxWidth: 320 }} /></div>
      {!rows ? <SkeletonTable rows={5} columns={5} /> : rows.length === 0 ? (
        <div className="card"><EmptyState icon="inbox" title={search ? 'No matches' : 'Nobody yet'} line="People show up here once they get an email, visit a landing page or opt in to SMS or WhatsApp." /></div>
      ) : (
        <div className="card table-wrap"><table>
          <thead><tr><th>Person</th><th>Stage</th><th>Score</th><th>Best channel</th><th>Last seen</th></tr></thead>
          <tbody>{rows.map((r) => (
            <tr key={r.key} {...rowOpener(() => open(r.key))} tabIndex={0}>
              <td><strong>{r.name || r.email || r.phone || 'Anonymous visitor'}</strong>{(r.name || !r.email) && <div className="muted small">{r.email || r.phone || r.key.slice(0, 12)}</div>}</td>
              <td>{stageLabel(r.stage)}</td>
              <td><div className={m.rate}><span>{r.score}</span><div className={`${m.bar} ${r.score >= 50 ? m.good : ''}`}><i style={{ width: `${r.score}%` }} /></div></div></td>
              <td>{channelLabel(r.channel)}{r.source && <div className="muted small">from {r.source}</div>}</td>
              <td>{r.last_seen ? dayText(r.last_seen) : '-'}</td>
            </tr>
          ))}</tbody>
        </table></div>
      )}
      <Drawer open={!!peek} title={peek?.profile.name || peek?.profile.email || peek?.profile.phone || 'Visitor'} subtitle={`${stageLabel(peek?.profile.stage || '')} · score ${peek?.profile.score ?? 0}`} onClose={() => setPeek(null)}>
        {peek && <>
          <Facts items={[
            ['Emails', `${peek.profile.emails_sent} sent, ${peek.profile.emails_opened} opened, ${peek.profile.emails_clicked} clicked`],
            ['Website', `${peek.profile.visits} visits, ${peek.profile.forms} forms`],
            ['Can reach by', [peek.profile.email_ok && 'Email', peek.profile.sms_ok && 'SMS', peek.profile.whatsapp_ok && 'WhatsApp'].filter(Boolean).join(', ') || 'Website only'],
            ['Best channel', channelLabel(peek.profile.channel)],
            ['Came from', peek.profile.source || '-'],
            ['Purchases', (peek.profile as any).orders ? `${(peek.profile as any).orders} orders, ${Math.round((peek.profile as any).revenue).toLocaleString()} total` : 'None yet'],
            ['RFM group', (peek.profile as any).rfm_segment ? `${RFM_LABEL[(peek.profile as any).rfm_segment]} (R${(peek.profile as any).rfm.r} F${(peek.profile as any).rfm.f} M${(peek.profile as any).rfm.m}) · churn risk ${(peek.profile as any).churn_risk}` : '-'],
            ['Churn risk', (peek.profile as any).churn_probability ? `${(peek.profile as any).churn_probability}% likely to stop engaging` : 'Low'],
            ['Lifetime value', (peek.profile as any).ltv_score ? `$${Math.round((peek.profile as any).ltv_score).toLocaleString()}` : 'Unknown'],
            ['Buy propensity', (peek.profile as any).propensity_to_buy ? `${(peek.profile as any).propensity_to_buy}% likely to purchase` : 'Low'],
            ['Last action', (peek.profile as any).last_event || '-']
          ]} />
          {recs.length > 0 && <><h3 className={m.title}>Recommended for them</h3>
            <ul className="small">{recs.map((r) => <li key={r.product}><strong>{r.product}</strong> <span className="muted">· {r.reason}</span></li>)}</ul></>}
          <h3 className={m.title}>What they see right now</h3>
          {CHANNELS.map((c) => {
            const hit = peek.channels[c.key];
            return (
              <div key={c.key} className={m.block}>
                <div className={m.blockHead}><strong>{c.label}</strong><span className="muted small">{hit ? hit.name : 'Standard content'}</span></div>
                {hit && <div className="small">{hit.content.headline && <strong>{hit.content.headline}</strong>}{hit.content.text && <div>{hit.content.text}</div>}{hit.content.button && <div className="muted">Button: {hit.content.button}</div>}</div>}
              </div>
            );
          })}
        </>}
      </Drawer>
    </>
  );
}

type Field = { key: string; label: string; secret?: boolean; optional?: boolean; hint?: string };
type PlatformDef = { key: string; label: string; account: string; accountHint: string; fields: Field[]; file?: { name: string; head: string[]; where: string }; docs: string };
const PLATFORMS: PlatformDef[] = [
  { key: 'meta', label: 'Facebook and Instagram', account: 'Ad account ID', accountHint: 'act_1234567890 or just the digits',
    fields: [{ key: 'access_token', label: 'System user access token', secret: true, hint: 'Business settings → System users → Generate token with ads_management' }],
    file: { name: 'meta-custom-audience', head: ['email', 'phone'], where: 'Ads Manager → Audiences → Custom audience → Customer list' },
    docs: 'https://developers.facebook.com/docs/marketing-api/audiences/guides/custom-audiences' },
  { key: 'google', label: 'Google Ads', account: 'Customer ID', accountHint: '123-456-7890',
    fields: [
      { key: 'login_customer_id', label: 'Manager (MCC) ID', optional: true, hint: 'Only if you sign in through a manager account' },
      { key: 'developer_token', label: 'Developer token', secret: true },
      { key: 'client_id', label: 'OAuth client ID', secret: true },
      { key: 'client_secret', label: 'OAuth client secret', secret: true },
      { key: 'refresh_token', label: 'Refresh token', secret: true }
    ],
    file: { name: 'google-customer-match', head: ['Email', 'Phone'], where: 'Tools → Audience manager → Customer lists → Upload (hashed)' },
    docs: 'https://developers.google.com/google-ads/api/docs/remarketing/audience-segments/customer-match/get-started' },
  { key: 'tiktok', label: 'TikTok', account: 'Advertiser ID', accountHint: '7012345678901234567',
    fields: [{ key: 'access_token', label: 'Long-term access token', secret: true, hint: 'TikTok for Business developer app with Audience Management' }],
    file: { name: 'tiktok-custom-audience', head: ['email_sha256', 'phone_sha256'], where: 'Assets → Audiences → Custom audience → Customer file (SHA256)' },
    docs: 'https://business-api.tiktok.com/portal/docs?id=1739940570793985' },
  { key: 'snapchat', label: 'Snapchat', account: 'Ad account ID', accountHint: 'The UUID in Ads Manager',
    fields: [{ key: 'client_id', label: 'OAuth client ID', secret: true }, { key: 'client_secret', label: 'OAuth client secret', secret: true }, { key: 'refresh_token', label: 'Refresh token', secret: true }],
    docs: 'https://developers.snap.com/api/marketing-api/Ads-API/audience-match' },
  { key: 'x', label: 'X (Twitter)', account: 'Ads account ID', accountHint: '18ce54d4x5t',
    fields: [{ key: 'consumer_key', label: 'API key', secret: true }, { key: 'consumer_secret', label: 'API key secret', secret: true },
      { key: 'access_token', label: 'Access token', secret: true }, { key: 'access_secret', label: 'Access token secret', secret: true }],
    docs: 'https://developer.x.com/en/docs/x-ads-api/audiences/overview' },
  { key: 'linkedin', label: 'LinkedIn', account: 'Ad account ID', accountHint: '508123456',
    fields: [{ key: 'access_token', label: 'Access token (rw_ads, rw_dmp_segments)', secret: true },
      { key: 'client_id', label: 'Client ID', secret: true, optional: true, hint: 'With a refresh token, Get-ly renews the access token itself' },
      { key: 'client_secret', label: 'Client secret', secret: true, optional: true }, { key: 'refresh_token', label: 'Refresh token', secret: true, optional: true }],
    docs: 'https://learn.microsoft.com/en-us/linkedin/marketing/matched-audiences/create-and-manage-segments' },
  { key: 'amazon', label: 'Amazon Ads', account: 'Profile ID', accountHint: 'From the Amazon Ads profiles list',
    fields: [
      { key: 'region', label: 'Region (na, eu or fe)', optional: true }, { key: 'country', label: 'Country code', optional: true, hint: 'Two letters, like US or GB' },
      { key: 'audience_id', label: 'DSP audience ID', hint: 'Make a hashed-records audience in Amazon DSP first' },
      { key: 'client_id', label: 'Login with Amazon client ID', secret: true }, { key: 'client_secret', label: 'Client secret', secret: true }, { key: 'refresh_token', label: 'Refresh token', secret: true }
    ],
    docs: 'https://advertising.amazon.com/API/docs/en-us/dsp-audiences' }
];
const platformLabel = (k: string) => PLATFORMS.find((p) => p.key === k)?.label || k;

type AdConn = { platform: string; account_id: string; config: Record<string, string>; has_keys: boolean; status: string; account_name: string | null; last_error: string | null; checked_at: string | null };
type AdSync = { id: string; platform: string; name: string; status: string; matched: number; uploaded: number; error: string | null; created_at: string };

async function adsApi(body: Record<string, unknown>) {
  const [{ data }, tenant] = await Promise.all([getSupabase().auth.getSession(), currentTenantId()]);
  const response = await fetch('/api/marketing/ads', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${data.session?.access_token || ''}` },
    body: JSON.stringify({ ...body, tenant })
  });
  const out = await response.json().catch(() => null);
  if (!response.ok) throw new Error(out?.error || 'That didn’t work. Please try again.');
  return out;
}

function AdAudiences() {
  const account = useAccount();
  const [audience, setAudience] = useState<AudienceRule>({ stages: ['engaged', 'lead'] });
  const [name, setName] = useState('Get-ly engaged and leads');
  const [result, setResult] = useState<{ matched: number; rows: { email: string | null; phone: string | null }[] } | null>(null);
  const [state, setState] = useState<{ connections: AdConn[]; syncs: AdSync[] } | null>(null);
  const [connecting, setConnecting] = useState<PlatformDef | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const loadState = useCallback(async () => {
    try { setState(await rpc('marketing', 'ad_connections_list')); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { loadState(); }, [loadState]);
  useEffect(() => { setResult(null); }, [audience]);

  const build = () => run(async () => {
    try { setResult(await rpc('marketing', 'ad_audience', { p_audience: audience })); setError(''); }
    catch (err: any) { setError(err.message); }
  });
  const download = (p: PlatformDef) => {
    if (!result || !p.file) return;
    downloadCsv(`${p.file.name}-${new Date().toISOString().slice(0, 10)}.csv`, [p.file.head, ...result.rows.map((r) => [r.email || '', r.phone || ''])]);
    toast.success('Downloaded', { detail: `Upload it in ${p.file.where}.` });
  };
  const check = (p: PlatformDef) => run(async () => {
    try {
      const out = await adsApi({ action: 'check', platform: p.key });
      if (out.ok) toast.success(`${p.label} is connected`, { detail: out.account_name });
      else toast.error(`${p.label} said no`, { detail: out.error });
    } catch (err: any) { toast.error('Couldn’t check', { detail: err.message }); }
    loadState();
  });
  const sync = (p: PlatformDef) => run(async () => {
    try {
      const out = await adsApi({ action: 'sync', platform: p.key, name, audience });
      if (out.ok) toast.success(`Sent to ${p.label}`, { detail: `${out.uploaded} people uploaded. Matching takes the platform up to 48 hours.` });
      else toast.error(`${p.label} didn’t take it`, { detail: out.error });
    } catch (err: any) { toast.error('Couldn’t send', { detail: err.message }); }
    loadState();
  });
  const disconnect = (p: PlatformDef) => run(async () => {
    if (!window.confirm(`Disconnect ${p.label}? The saved keys are deleted. Audiences already on ${p.label} stay there.`)) return;
    try { await rpc('marketing', 'ad_disconnect', { p_platform: p.key }); toast.info('Disconnected'); loadState(); }
    catch (err: any) { toast.error('Couldn’t disconnect', { detail: err.message }); }
  });

  const conn = (k: string) => state?.connections.find((c) => c.platform === k);
  return (
    <div className="stack">
      <div className={m.grid}>
        <div className="card"><div className={m.fields}>
          <h3 className={m.title}>1. Pick the segment</h3>
          <label>Audience name on the ad platforms<input value={name} onChange={(e) => setName(e.target.value)} maxLength={100} /></label>
          <span className={m.hint}>Sending again with the same name adds to the same audience instead of making a new one.</span>
          <AudienceFields value={audience} onChange={setAudience} />
          {error && <ErrorNotice message={error} />}
          <div className="form-actions"><button className="primary" onClick={build} disabled={busy}>Count people</button></div>
          {result && <div className="stats">
            <div className="card"><div className="stat-label">In the segment</div><div className="stat-value">{result.matched}</div></div>
            <div className="card"><div className="stat-label">Matchable</div><div className="stat-value">{result.rows.length}</div><span className="muted">Email or phone, not unsubscribed</span></div>
          </div>}
        </div></div>
        <div className="card"><div className={m.fields}>
          <h3 className={m.title}>2. Send it to your ad accounts</h3>
          <span className={m.hint}>Each company connects its own accounts with its own keys. Emails and phones are SHA-256 hashed before they leave Get-ly.</span>
          {PLATFORMS.map((p) => {
            const c = conn(p.key);
            return (
              <div key={p.key} className={m.block}>
                <div className={m.blockHead}>
                  <strong>{p.label}</strong>
                  {c && <span className={`badge ${c.status === 'ok' ? 'paid' : c.status === 'error' ? 'failed' : 'draft'}`}>{c.status === 'ok' ? 'Connected' : c.status === 'error' ? 'Problem' : 'Not checked'}</span>}
                </div>
                {c && <span className="small muted">{c.account_name || c.account_id}{c.last_error ? ` · ${c.last_error}` : ''}</span>}
                <div className={m.row}>
                  {c ? <>
                    <button className="small primary" disabled={busy || !name.trim()} onClick={() => sync(p)}>Send audience</button>
                    {account?.isManager && <button className="small" disabled={busy} onClick={() => check(p)}>Check</button>}
                    {account?.isManager && <button className="small ghost" disabled={busy} onClick={() => setConnecting(p)}>Edit</button>}
                    {account?.isManager && <button className="small ghost" disabled={busy} onClick={() => disconnect(p)}>Disconnect</button>}
                  </> : account?.isManager ? <button className="small" onClick={() => setConnecting(p)}>Connect</button> : <span className="muted small">An owner or admin connects this</span>}
                  {p.file && result && result.rows.length > 0 && <button className="small ghost" onClick={() => download(p)}>Download file</button>}
                </div>
              </div>
            );
          })}
        </div></div>
      </div>
      {!!state?.syncs.length && (
        <div className="card table-wrap"><table>
          <thead><tr><th>Audience</th><th>Platform</th><th>Uploaded</th><th>When</th><th>Result</th></tr></thead>
          <tbody>{state.syncs.map((s) => (
            <tr key={s.id}>
              <td><strong>{s.name}</strong></td>
              <td>{platformLabel(s.platform)}</td>
              <td>{s.uploaded} of {s.matched}</td>
              <td>{dayText(s.created_at)}</td>
              <td><span className={`badge ${s.status === 'done' ? 'paid' : s.status === 'failed' ? 'failed' : 'draft'}`}>{s.status === 'done' ? 'Sent' : s.status === 'failed' ? 'Failed' : 'Sending'}</span>{s.error && <div className="muted small">{s.error}</div>}</td>
            </tr>
          ))}</tbody>
        </table></div>
      )}
      <p className={m.hint}>Ad platforms need roughly 100 to 1,000 matched people before they show ads to a list. Only send people who agreed to marketing under your privacy policy.</p>
      {connecting && <ConnectModal platform={connecting} existing={conn(connecting.key)} onClose={() => setConnecting(null)} onDone={() => { setConnecting(null); loadState(); }} />}
    </div>
  );
}

function ConnectModal({ platform, existing, onClose, onDone }: { platform: PlatformDef; existing?: AdConn; onClose: () => void; onDone: () => void }) {
  const [accountId, setAccountId] = useState(existing?.account_id || '');
  const [values, setValues] = useState<Record<string, string>>(existing?.config || {});
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      const config: Record<string, string> = {};
      const secrets: Record<string, string> = {};
      platform.fields.forEach((f) => { const v = (values[f.key] || '').trim(); if (v) (f.secret ? secrets : config)[f.key] = v; });
      try {
        await rpc('marketing', 'ad_save_connection', { p_platform: platform.key, p_account: accountId, p_config: config, p_secrets: secrets });
        const out = await adsApi({ action: 'check', platform: platform.key }).catch((err) => ({ ok: false, error: err.message }));
        if (out.ok) toast.success(`${platform.label} connected`, { detail: out.account_name });
        else toast.error(`Saved, but ${platform.label} said no`, { detail: out.error });
        onDone();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={`Connect ${platform.label}`} onClose={onClose}>
      <form onSubmit={submit} className={m.fields}>
        <label>{platform.account}<input value={accountId} onChange={(e) => setAccountId(e.target.value)} placeholder={platform.accountHint} required /></label>
        {platform.fields.map((f) => (
          <label key={f.key}>{f.label}{f.optional ? ' (optional)' : ''}
            <input type={f.secret ? 'password' : 'text'} autoComplete="off" value={values[f.key] || ''}
              placeholder={f.secret && existing?.has_keys ? 'Saved. Leave blank to keep it.' : ''}
              onChange={(e) => setValues({ ...values, [f.key]: e.target.value })} required={!f.optional && !(f.secret && existing?.has_keys)} />
            {f.hint && <span className={m.hint}>{f.hint}</span>}
          </label>
        ))}
        <span className={m.hint}>Use your own live keys. They’re stored encrypted and only the server can read them. <a href={platform.docs} target="_blank" rel="noreferrer">Where to find them</a></span>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button className="primary" disabled={busy}>Save and check</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
