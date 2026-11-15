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
import { rpc } from '@/lib/db';
import { dayText, pctText } from '@/lib/marketing';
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
  { key: 'lead', label: 'Lead' }, { key: 'dormant', label: 'Gone quiet' }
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
type AudienceRule = { stages?: string[]; channels?: string[]; sources?: string[]; min_score?: number; max_score?: number };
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
  if (a.min_score || (a.max_score != null && a.max_score < 100)) parts.push(`score ${a.min_score || 0}–${a.max_score ?? 100}`);
  return parts.length ? parts.join(', ') : 'Everyone';
}

function AudienceFields({ value, onChange }: { value: AudienceRule; onChange: (v: AudienceRule) => void }) {
  const toggle = (key: 'stages' | 'channels', item: string) => {
    const cur = value[key] || [];
    onChange({ ...value, [key]: cur.includes(item) ? cur.filter((x) => x !== item) : [...cur, item] });
  };
  return (
    <>
      <div><div className="stat-label">Stage (none ticked means everyone)</div>
        <div className={m.row}>{STAGES.map((s) => (
          <label key={s.key} className={m.check}><input type="checkbox" checked={!!value.stages?.includes(s.key)} onChange={() => toggle('stages', s.key)} />{s.label}</label>
        ))}</div></div>
      <div><div className="stat-label">Best channel for them</div>
        <div className={m.row}>{CHANNELS.slice(0, 4).map((c) => (
          <label key={c.key} className={m.check}><input type="checkbox" checked={!!value.channels?.includes(c.key)} onChange={() => toggle('channels', c.key)} />{c.label}</label>
        ))}</div></div>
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

  const open = async (key: string) => {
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
            ['Came from', peek.profile.source || '-']
          ]} />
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

const PLATFORMS = [
  { key: 'meta', label: 'Facebook and Instagram', file: 'meta-custom-audience', head: ['email', 'phone'], where: 'Meta Ads Manager → Audiences → Create audience → Custom audience → Customer list' },
  { key: 'google', label: 'Google Ads', file: 'google-customer-match', head: ['Email', 'Phone'], where: 'Google Ads → Tools → Audience manager → Customer lists → Upload (hashed)' },
  { key: 'tiktok', label: 'TikTok', file: 'tiktok-custom-audience', head: ['email_sha256', 'phone_sha256'], where: 'TikTok Ads Manager → Assets → Audiences → Custom audience → Customer file (SHA256)' }
];

function AdAudiences() {
  const [audience, setAudience] = useState<AudienceRule>({ stages: ['engaged', 'lead'] });
  const [result, setResult] = useState<{ matched: number; rows: { email: string | null; phone: string | null }[] } | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const build = () => run(async () => {
    try { setResult(await rpc('marketing', 'ad_audience', { p_audience: audience })); setError(''); }
    catch (err: any) { setError(err.message); }
  });
  useEffect(() => { setResult(null); }, [audience]);

  const download = (p: typeof PLATFORMS[number]) => {
    if (!result) return;
    downloadCsv(`${p.file}-${new Date().toISOString().slice(0, 10)}.csv`, [p.head, ...result.rows.map((r) => [r.email || '', r.phone || ''])]);
    toast.success('Downloaded', { detail: `Upload it in ${p.where}.` });
  };

  return (
    <div className={m.grid}>
      <div className="card"><div className={m.fields}>
        <h3 className={m.title}>Pick the segment</h3>
        <AudienceFields value={audience} onChange={setAudience} />
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button className="primary" onClick={build} disabled={busy}>Build audience</button></div>
      </div></div>
      <div className="card">
        {!result ? <EmptyState icon="inbox" title="Build a segment to export it" line="Emails and phone numbers are hashed with SHA-256 in the database, the way Meta, Google and TikTok ask for them. Plain addresses never leave Get-ly." /> : (
          <div className={m.fields}>
            <div className="stats">
              <div className="card"><div className="stat-label">People in the segment</div><div className="stat-value">{result.matched}</div></div>
              <div className="card"><div className="stat-label">Matchable on ad platforms</div><div className="stat-value">{result.rows.length}</div><span className="muted">Have an email or phone, not unsubscribed</span></div>
            </div>
            {result.rows.length === 0 ? <p className={m.hint}>Nobody in this segment has an email or phone yet. Anonymous visitors can’t be sent to ad platforms.</p>
              : PLATFORMS.map((p) => (
                <div key={p.key} className={m.block}>
                  <div className={m.blockHead}><strong>{p.label}</strong><button className="small" onClick={() => download(p)}>Download file</button></div>
                  <span className={m.hint}>{p.where}</span>
                </div>
              ))}
            <p className={m.hint}>Ad platforms need at least 100 to 1,000 matched people before they show ads to a list. Only upload people who agreed to marketing under your privacy policy.</p>
          </div>
        )}
      </div>
    </div>
  );
}
