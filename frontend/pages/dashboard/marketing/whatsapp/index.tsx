import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import MarketingNav from '@/components/MarketingNav';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { CAMPAIGN_STATUS, WhatsAppTabs, money, useSendWhileOpen, whenText } from '@/components/WhatsAppParts';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';

export default function WhatsAppCampaigns() {
  return <AppShell><CampaignsApp /></AppShell>;
}

type Template = { id: string; name: string; language: string; category: string; body: string; variables: number; risks: string[] };
type Campaign = { id: string; name: string; status: string; mode: string | null; created_at: string; launched_at: string | null; template: string;
  total: number; queued: number; sent: number; delivered: number; read: number; failed: number; skipped: number };
export type Overview = {
  role: string;
  connection: { saved: boolean; mode: string; phone_number_id: string | null; waba_id: string | null; display_phone: string | null; has_token: boolean;
    has_app_secret: boolean; verify_token: string | null; country_code: string | null; currency: string; marketing_rate: number | null; utility_rate: number | null;
    provider?: 'meta' | 'waboom'; vendor_uid?: string | null };
  consent: { opted_in: number; opted_out: number; unknown: number };
  templates: Template[]; campaigns: Campaign[]; tags: { id: string; name: string }[]; lists: { id: string; name: string }[];
};
type Audience = { with_phone: number; opted_in: number; not_opted_in: number; rate: number | null; currency: string; estimate: number | null };

type View = 'all' | 'draft' | 'sending' | 'done';
const VIEWS: View[] = ['all', 'draft', 'sending', 'done'];
const VIEW_NAMES: Record<View, string> = { all: 'All', draft: 'Drafts', sending: 'Sending', done: 'Sent' };
const inView = (c: Campaign, v: View) => v === 'all' || (v === 'draft' ? c.status === 'draft' : v === 'sending' ? c.queued > 0 : c.status !== 'draft' && c.queued === 0);

function CampaignsApp() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [open, setOpen] = useState(false);
  const [q, setQ] = useState('');
  const view: View = VIEWS.includes(router.query.status as View) ? (router.query.status as View) : 'all';
  const setView = (v: View) => router.replace({ pathname: router.pathname, query: v === 'all' ? {} : { status: v } }, undefined, { shallow: true, scroll: false });

  const load = useCallback(async () => {
    try { setData(await rpc<Overview>('marketing', 'wa_overview')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);
  useSendWhileOpen(!!data?.campaigns.some((c) => c.queued > 0), load);

  const head = (
    <PageHead title="WhatsApp campaigns" line="Send an approved WhatsApp template to the people who agreed to hear from you, and see who got it, read it and bought.">
      {canEdit && <button className="primary" onClick={() => setOpen(true)} disabled={!data}>New campaign</button>}
    </PageHead>
  );
  const top = <><MarketingNav /><WhatsAppTabs />{head}</>;
  if (error) return <div className="stack">{top}<ErrorNotice title="WhatsApp campaigns didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack" aria-busy="true">{top}<SkeletonStats count={4} /><SkeletonTable rows={4} columns={6} /></div>;

  const totals = data.campaigns.reduce((a, c) => ({ sent: a.sent + c.sent, delivered: a.delivered + c.delivered, read: a.read + c.read }), { sent: 0, delivered: 0, read: 0 });
  const live = data.connection.mode === 'live';
  const term = q.trim().toLowerCase();
  const matches = data.campaigns.filter((c) => !term || `${c.name} ${c.template}`.toLowerCase().includes(term));
  const shown = matches.filter((c) => inView(c, view));
  const clear = () => { setQ(''); setView('all'); };
  // Campaigns where a noticeable share didn't go out are the ones to look at first.
  const failing = data.campaigns.filter((c) => c.total > 0 && (c.failed + c.skipped) / c.total >= 0.1);
  const pctOf = (a: number, b: number) => (b ? Math.round((a / b) * 100) : 0);

  return (
    <div className="stack">
      {top}
      {!live && (
        <p className="notice">Test mode: campaigns are simulated and nobody gets a message. <Link href="/dashboard/marketing/whatsapp/settings">Connect WhatsApp</Link> to send for real.</p>
      )}
      <div className="stats">
        <Stat label="Read" value={`${pctOf(totals.read, totals.delivered)}%`} note={`${totals.read.toLocaleString()} of ${totals.delivered.toLocaleString()} delivered`} />
        <Stat label="Delivered" value={`${pctOf(totals.delivered, totals.sent)}%`} note={`${totals.delivered.toLocaleString()} of ${totals.sent.toLocaleString()} sent`}
          tone={totals.sent ? (totals.delivered / totals.sent < 0.9 ? 'warn' : 'good') : undefined} />
        <Stat label="Sent" value={totals.sent.toLocaleString()} note="All campaigns" />
        <Stat label="Opted in" value={data.consent.opted_in.toLocaleString()} note={`${data.consent.opted_out.toLocaleString()} opted out`} href="/dashboard/marketing/whatsapp/consent" />
      </div>

      {(failing.length > 0 || (data.consent.unknown > 0 && canEdit)) && (
        <section className="card" aria-labelledby="wa-next">
          <h2 id="wa-next" className={m.title}>Needs your attention</h2>
          <ul className={m.attention}>
            {failing.map((c) => (
              <li key={c.id}><span><span className="badge warn">Not delivered</span> <strong>{c.name}</strong>: {(c.failed + c.skipped).toLocaleString()} of {c.total.toLocaleString()} didn’t go out.</span>
                <Link className="button ghost" href={`/dashboard/marketing/whatsapp/${c.id}`}>See why<span className="sr-only">: {c.name}</span></Link></li>
            ))}
            {data.consent.unknown > 0 && canEdit && (
              <li><span>{data.consent.unknown.toLocaleString()} numbers haven’t said yes or no yet, so they can’t get marketing messages.</span>
                <Link className="button ghost" href="/dashboard/marketing/whatsapp/consent">Review consent</Link></li>
            )}
          </ul>
        </section>
      )}

      {data.campaigns.length === 0 ? (
        <div className="card">
          <EmptyState icon="social" title="No WhatsApp campaigns yet"
            line={data.templates.length ? 'Pick a template and a CRM tag or list, check the cost, and send.' : 'Start by adding the template you created in WhatsApp Manager.'}
            action={canEdit ? (data.templates.length ? { label: 'New campaign', onClick: () => setOpen(true) } : { label: 'Add a template', onClick: () => router.push('/dashboard/marketing/whatsapp/templates') }) : undefined} />
        </div>
      ) : (<>
        <div className={m.toolbar}>
          <input type="search" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Search by name or template" aria-label="Search WhatsApp campaigns" />
          <Segmented label="Filter campaigns by status" value={view} onChange={setView}
            options={VIEWS.map((v) => ({ value: v, label: `${VIEW_NAMES[v]} ${matches.filter((c) => inView(c, v)).length}` }))} />
        </div>
        <p className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'campaign' : 'campaigns'} shown</p>
        {shown.length === 0 ? (
          <div className="card"><EmptyState compact icon="social" title="No campaigns match" line="Nothing fits this search and status." action={{ label: 'Clear filters', onClick: clear }} /></div>
        ) : (
        <div className="card table-wrap">
          <table>
            <caption className="sr-only">WhatsApp campaigns</caption>
            <thead><tr><th scope="col">Campaign</th><th scope="col">Status</th><th scope="col" className={m.hideSm}>Launched</th><th scope="col" className={`num ${m.hideSm}`}>People</th><th scope="col" className={`num ${m.hideSm}`}>Delivered</th><th scope="col" className="num">Read</th><th scope="col" className="num">Failed</th></tr></thead>
            <tbody>
              {shown.map((c) => {
                const st = CAMPAIGN_STATUS[c.status] || CAMPAIGN_STATUS.draft;
                return (
                  <tr key={c.id} onClick={() => router.push(`/dashboard/marketing/whatsapp/${c.id}`)} className={m.rowLink}>
                    <td className="wrap"><Link href={`/dashboard/marketing/whatsapp/${c.id}`} onClick={(e) => e.stopPropagation()}><strong>{c.name}</strong></Link>
                      <div className="muted small">{c.template}{c.mode === 'test' ? ' · simulated' : ''}</div></td>
                    <td><span className={`badge ${st.badge}`}>{st.label}</span>{c.queued > 0 && <div className="muted small">{c.queued} waiting</div>}</td>
                    <td className={m.hideSm}>{whenText(c.launched_at)}</td>
                    <td className={`num ${m.hideSm}`}>{c.total ? c.total.toLocaleString() : '-'}</td>
                    <td className={`num ${m.hideSm}`}>{c.delivered.toLocaleString()}</td>
                    <td className="num">{c.read}</td>
                    <td className="num">{c.failed + c.skipped ? <span style={{ color: 'var(--warn)' }}><strong>{(c.failed + c.skipped).toLocaleString()}</strong></span> : '-'}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
        )}
      </>)}
      {open && <NewCampaign data={data} onClose={() => setOpen(false)} onCreated={(id) => router.push(`/dashboard/marketing/whatsapp/${id}`)} />}
    </div>
  );
}

function NewCampaign({ data, onClose, onCreated }: { data: Overview; onClose: () => void; onCreated: (id: string) => void }) {
  const [name, setName] = useState('');
  const [templateId, setTemplateId] = useState(data.templates[0]?.id || '');
  const [audience, setAudience] = useState(data.tags[0] ? `tag:${data.tags[0].id}` : data.lists[0] ? `list:${data.lists[0].id}` : '');
  const [values, setValues] = useState<string[]>([]);
  const [reach, setReach] = useState<Audience | null>(null);
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const template = data.templates.find((t) => t.id === templateId);
  const [kind, id] = audience.split(':');

  useEffect(() => { setValues(Array.from({ length: template?.variables || 0 }, (_, i) => values[i] ?? (i === 0 ? '{name}' : ''))); }, [templateId]); // eslint-disable-line react-hooks/exhaustive-deps
  useEffect(() => {
    if (!id) { setReach(null); return; }
    let live = true;
    rpc<Audience>('marketing', 'wa_audience', { p_tag: kind === 'tag' ? id : null, p_list: kind === 'list' ? id : null, p_category: template?.category || 'marketing' })
      .then((r) => { if (live) setReach(r); }).catch(() => { if (live) setReach(null); });
    return () => { live = false; };
  }, [kind, id, template?.category]);

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const created = await rpc<string>('marketing', 'wa_create_campaign', {
          p_name: name, p_template: templateId, p_tag: kind === 'tag' ? id : null, p_list: kind === 'list' ? id : null, p_values: values
        });
        toast.success('Campaign saved as a draft', { detail: 'Check it over, then send it.' });
        onCreated(created);
      } catch (err: any) { setProblem(err.message); }
    });
  };

  if (!data.templates.length) {
    return (
      <Modal title="New WhatsApp campaign" onClose={onClose}>
        <EmptyState icon="social" title="Add a template first" line="WhatsApp only lets businesses start a conversation with a template Meta has approved."
          action={{ label: 'Go to templates', onClick: () => { window.location.href = '/dashboard/marketing/whatsapp/templates'; } }} />
      </Modal>
    );
  }

  return (
    <Modal title="New WhatsApp campaign" onClose={onClose}>
      <form onSubmit={submit}>
        <fieldset className={m.fields} disabled={busy}>
          <label>Name<input value={name} maxLength={120} required placeholder="Eid offer, March restock…" onChange={(e) => setName(e.target.value)} /></label>
          <label>Template
            <select value={templateId} onChange={(e) => setTemplateId(e.target.value)}>
              {data.templates.map((t) => <option key={t.id} value={t.id}>{t.name} ({t.language}, {t.category})</option>)}
            </select>
          </label>
          {template && <pre className={m.textPreview} style={{ padding: 12 }}>{template.body}</pre>}
          {template && template.risks.length > 0 && (
            <p className="notice small">This is a utility template, but “{template.risks.join('”, “')}” reads as promotional. Meta may charge it at the marketing rate.</p>
          )}
          {values.map((v, i) => (
            <label key={i}>{`Variable {{${i + 1}}}`}
              <input value={v} maxLength={500} required onChange={(e) => setValues(values.map((x, j) => (j === i ? e.target.value : x)))} />
              {i === 0 && <span className={m.hint}>Use {'{name}'} for each person’s first name (or “there” when we don’t know it).</span>}
            </label>
          ))}
          <label>Who gets it
            <select value={audience} onChange={(e) => setAudience(e.target.value)} required>
              {!data.tags.length && !data.lists.length && <option value="">Add a CRM tag or a marketing list first</option>}
              {data.tags.length > 0 && <optgroup label="CRM tag">{data.tags.map((t) => <option key={t.id} value={`tag:${t.id}`}>{t.name}</option>)}</optgroup>}
              {data.lists.length > 0 && <optgroup label="Marketing list">{data.lists.map((l) => <option key={l.id} value={`list:${l.id}`}>{l.name}</option>)}</optgroup>}
            </select>
          </label>
          {reach && (
            <div className={m.reach}>
              <strong>{reach.opted_in}</strong>
              <span className="muted small">
                opted in, of {reach.with_phone} with a phone number.{' '}
                {reach.estimate === null ? 'Add your per-message rates in Connection to see the cost.' : `About ${money(reach.estimate, reach.currency)} at your rate of ${money(reach.rate, reach.currency)} a message.`}
              </span>
            </div>
          )}
        </fieldset>
        {problem && <div role="alert"><ErrorNotice message={problem} /></div>}
        <div className="form-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy || !audience || !templateId} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save draft'}</button>
        </div>
      </form>
    </Modal>
  );
}
