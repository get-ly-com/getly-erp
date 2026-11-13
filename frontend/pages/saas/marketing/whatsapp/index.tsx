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
    has_app_secret: boolean; verify_token: string | null; country_code: string | null; currency: string; marketing_rate: number | null; utility_rate: number | null };
  consent: { opted_in: number; opted_out: number; unknown: number };
  templates: Template[]; campaigns: Campaign[]; tags: { id: string; name: string }[]; lists: { id: string; name: string }[];
};
type Audience = { with_phone: number; opted_in: number; not_opted_in: number; rate: number | null; currency: string; estimate: number | null };

function CampaignsApp() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [open, setOpen] = useState(false);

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
  if (error) return <div className="stack">{top}<div className="card"><EmptyState icon="error" title="WhatsApp campaigns didn’t load" line={error} action={{ label: 'Try again', onClick: load }} /></div></div>;
  if (!data) return <div className="stack">{top}<SkeletonStats count={4} /><SkeletonTable rows={4} columns={6} /></div>;

  const totals = data.campaigns.reduce((a, c) => ({ sent: a.sent + c.sent, delivered: a.delivered + c.delivered, read: a.read + c.read }), { sent: 0, delivered: 0, read: 0 });
  const live = data.connection.mode === 'live';

  return (
    <div className="stack">
      {top}
      {!live && (
        <p className="notice">Test mode: campaigns are simulated and nobody gets a message. <Link href="/saas/marketing/whatsapp/settings">Connect WhatsApp</Link> to send for real.</p>
      )}
      <div className="stats">
        <Link href="/saas/marketing/whatsapp/consent" className="card stat-link"><div className="stat-label">Opted in</div><div className="stat-value">{data.consent.opted_in}</div><span className="muted">{data.consent.opted_out} opted out</span></Link>
        <div className="card"><div className="stat-label">Sent</div><div className="stat-value">{totals.sent}</div><span className="muted">All campaigns</span></div>
        <div className="card"><div className="stat-label">Delivered</div><div className="stat-value">{totals.delivered}</div><span className="muted">{totals.sent ? Math.round((totals.delivered / totals.sent) * 100) : 0}% of sent</span></div>
        <div className="card"><div className="stat-label">Read</div><div className="stat-value">{totals.read}</div><span className="muted">{totals.delivered ? Math.round((totals.read / totals.delivered) * 100) : 0}% of delivered</span></div>
      </div>

      {data.campaigns.length === 0 ? (
        <div className="card">
          <EmptyState icon="social" title="No WhatsApp campaigns yet"
            line={data.templates.length ? 'Pick a template and a CRM tag or list, check the cost, and send.' : 'Start by adding the template you created in WhatsApp Manager.'}
            action={canEdit ? (data.templates.length ? { label: 'New campaign', onClick: () => setOpen(true) } : { label: 'Add a template', onClick: () => router.push('/saas/marketing/whatsapp/templates') }) : undefined} />
        </div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Campaign</th><th>Status</th><th>Launched</th><th className="num">People</th><th className="num">Delivered</th><th className="num">Read</th><th className="num">Failed</th></tr></thead>
            <tbody>
              {data.campaigns.map((c) => {
                const st = CAMPAIGN_STATUS[c.status] || CAMPAIGN_STATUS.draft;
                return (
                  <tr key={c.id} onClick={() => router.push(`/saas/marketing/whatsapp/${c.id}`)} style={{ cursor: 'pointer' }}>
                    <td className="wrap"><Link href={`/saas/marketing/whatsapp/${c.id}`} onClick={(e) => e.stopPropagation()}><strong>{c.name}</strong></Link>
                      <div className="muted small">{c.template}{c.mode === 'test' ? ' · simulated' : ''}</div></td>
                    <td><span className={`badge ${st.badge}`}>{st.label}</span>{c.queued > 0 && <div className="muted small">{c.queued} waiting</div>}</td>
                    <td>{whenText(c.launched_at)}</td>
                    <td className="num">{c.total || '-'}</td>
                    <td className="num">{c.delivered}</td>
                    <td className="num">{c.read}</td>
                    <td className="num">{c.failed + c.skipped || '-'}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}
      {open && <NewCampaign data={data} onClose={() => setOpen(false)} onCreated={(id) => router.push(`/saas/marketing/whatsapp/${id}`)} />}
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
          action={{ label: 'Go to templates', onClick: () => { window.location.href = '/saas/marketing/whatsapp/templates'; } }} />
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
        {problem && <ErrorNotice message={problem} />}
        <div className="form-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy || !audience || !templateId}>Save draft</button>
        </div>
      </form>
    </Modal>
  );
}
