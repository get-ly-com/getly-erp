import Link from 'next/link';
import { useRouter } from 'next/router';
import { useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import LandingView from '@/components/LandingView';
import MarketingNav from '@/components/MarketingNav';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { isUuid } from '@/lib/api';
import { post } from '@/lib/connectClient';
import { rpc } from '@/lib/db';
import { BlockItem, FORM_FIELDS, FormField, PageBlock, dateTimeText, slugify } from '@/lib/marketing';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';

export default function LandingPageEditor() {
  return <AppShell><EditorApp /></AppShell>;
}

type Page = { id: string; slug: string; title: string; description: string | null; status: string; blocks: PageBlock[]; thanks: string | null; utm_campaign: string | null; views: number; leads: number };
type Detail = {
  page: Page; url: string; company: string;
  leads: { id: string; name: string; email: string; status: string; at: string; utm_source: string | null; utm_campaign: string | null }[];
  sources: { source: string; visits: number; leads: number }[];
};
type Form = { title: string; slug: string; description: string; thanks: string; utm_campaign: string; blocks: PageBlock[] };

const LABEL: Record<PageBlock['type'], string> = {
  hero: 'Top section', text: 'Text', image: 'Image', features: 'Benefits', steps: 'How it works', proof: 'Customer quotes',
  faq: 'Questions', cta: 'Call to action', form: 'Sign-up form'
};
// What the two inputs of each list item mean, per block
const ITEM: Record<string, { title: string; text: string; add: string }> = {
  features: { title: 'Benefit', text: 'How you deliver it', add: 'Add benefit' },
  steps: { title: 'Step', text: 'What happens', add: 'Add step' },
  faq: { title: 'Question', text: 'Answer', add: 'Add question' },
  proof: { title: 'Their words (a real quote)', text: 'Who said it (first name, town)', add: 'Add quote' }
};
const NEW_BLOCK: Record<PageBlock['type'], PageBlock> = {
  hero: { type: 'hero', heading: '', text: '', button: 'Get started' },
  text: { type: 'text', heading: '', text: '' },
  image: { type: 'image', image: '', alt: '' },
  features: { type: 'features', heading: 'What you get', items: [{ title: '', text: '' }, { title: '', text: '' }, { title: '', text: '' }] },
  steps: { type: 'steps', heading: 'How it works', items: [{ title: 'Send the form', text: '' }, { title: '', text: '' }, { title: '', text: '' }] },
  proof: { type: 'proof', heading: 'What customers say', text: 'Add 2-3 real quotes from customers.', items: [] },
  faq: { type: 'faq', heading: 'Questions people ask first', items: [{ title: '', text: '' }] },
  cta: { type: 'cta', heading: '', text: 'No obligation. We reply within [1 working day].', button: 'Get started' },
  form: { type: 'form', heading: 'Tell us where to reach you', fields: ['name', 'email'], button: 'Send', consent: 'Email me news and offers. You can unsubscribe at any time.' }
};

type CopyKind = 'heading' | 'text' | 'button';

function Items({ kind, items, note, onChange }: { kind: string; items: BlockItem[]; note?: string; onChange: (items: BlockItem[]) => void }) {
  const words = ITEM[kind];
  const set = (n: number, patch: Partial<BlockItem>) => onChange(items.map((it, k) => (k === n ? { ...it, ...patch } : it)));
  return (
    <div className="stack" style={{ gap: 10 }}>
      {note && <span className={m.hint}>{note} Only real quotes, with permission. Nothing shows on the live page until you add one.</span>}
      {items.map((it, n) => (
        <div key={n} className={m.fields} style={{ borderLeft: '2px solid var(--border)', paddingLeft: 10 }}>
          <label>{words.title} {kind === 'steps' ? n + 1 : ''}<input value={it.title} maxLength={200} onChange={(e) => set(n, { title: e.target.value })} /></label>
          <label>{words.text}{kind === 'faq' || kind === 'proof'
            ? <textarea rows={kind === 'faq' ? 3 : 1} value={it.text} maxLength={1000} onChange={(e) => set(n, { text: e.target.value })} />
            : <input value={it.text} maxLength={1000} onChange={(e) => set(n, { text: e.target.value })} />}</label>
          <button type="button" className="ghost small" style={{ justifySelf: 'start' }} onClick={() => onChange(items.filter((_, k) => k !== n))}>Remove</button>
        </div>
      ))}
      {items.length < 12 && <button type="button" className="small" style={{ justifySelf: 'start' }} onClick={() => onChange([...items, { title: '', text: '' }])}><Icon name="plus" size={14} /> {words.add}</button>}
    </div>
  );
}

// Asks Claude for three other wordings of one field; clicking one puts it in the field.
function Suggest({ page, kind, current, onPick }: { page: string; kind: CopyKind; current: string; onPick: (text: string) => void }) {
  const [options, setOptions] = useState<string[]>([]);
  const [busy, setBusy] = useState(false);
  const ask = async () => {
    setBusy(true);
    try {
      const r = await post<{ options: string[] }>('/api/marketing/copy', { page, kind, current });
      setOptions(r.options);
    } catch (err: any) { toast.error('No suggestions', { detail: err.message }); }
    setBusy(false);
  };
  return (
    <span className={m.hint}>
      <button type="button" className="ghost small" onClick={ask} disabled={busy}>{busy ? 'Thinking…' : options.length ? 'Other ideas' : 'Suggest wording'}</button>
      {options.length > 0 && (
        <span className={m.chips}>
          {options.map((o) => <button key={o} type="button" className="small" title="Use this" onClick={() => { onPick(o); setOptions([]); }}>{o}</button>)}
          <button type="button" className="ghost small" aria-label="Close suggestions" onClick={() => setOptions([])}><Icon name="x" size={12} /></button>
        </span>
      )}
    </span>
  );
}

function EditorApp() {
  const router = useRouter();
  const id = typeof router.query.id === 'string' ? router.query.id : '';
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [detail, setDetail] = useState<Detail | null>(null);
  const [form, setForm] = useState<Form | null>(null);
  const [dirty, setDirty] = useState(false);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    if (!isUuid(id)) { setError('Page not found'); return; }
    try {
      const d = await rpc<Detail>('marketing', 'page_detail', { p_id: id });
      setDetail(d);
      setForm({ title: d.page.title, slug: d.page.slug, description: d.page.description || '', thanks: d.page.thanks || '', utm_campaign: d.page.utm_campaign || '', blocks: d.page.blocks || [] });
      setDirty(false);
      setError('');
    } catch (err: any) { setError(err.message); }
  }, [id]);
  useEffect(() => { if (router.isReady) load(); }, [router.isReady, load]);

  const set = (patch: Partial<Form>) => { setForm((now) => (now ? { ...now, ...patch } : now)); setDirty(true); };

  const save = async (quiet = false) => {
    if (!form || !detail) return false;
    try {
      await rpc('marketing', 'save_page', { p_id: detail.page.id, p_data: form });
      setDirty(false);
      if (!quiet) toast.success('Saved');
      return true;
    } catch (err: any) {
      toast.error('Couldn’t save', { detail: err.message });
      return false;
    }
  };

  const publish = (on: boolean) => run(async () => {
    if (dirty && !(await save(true))) return;
    try {
      await rpc('marketing', 'publish_page', { p_id: detail!.page.id, p_publish: on });
      toast.success(on ? 'Your page is live' : 'Page taken offline', { detail: on ? `Share /lp/${form!.slug}` : 'The address shows "not found" until you publish again.' });
      load();
    } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });

  const remove = () => run(async () => {
    if (!window.confirm('Delete this page? Its leads stay in the CRM.')) return;
    try {
      await rpc('marketing', 'delete_page', { p_id: detail!.page.id });
      toast.info('Page deleted');
      router.push('/saas/marketing/pages');
    } catch (err: any) { toast.error('Couldn’t delete it', { detail: err.message }); }
  });

  if (error) return <div className="stack"><MarketingNav /><div className="card"><EmptyState icon="error" title="This page didn’t load" line={error} action={{ label: 'All landing pages', href: '/saas/marketing/pages' }} /></div></div>;
  if (!detail || !form) return <div className="stack"><MarketingNav /><Skeleton height={36} width="40%" /><div className={m.editor}><Skeleton height={420} radius={12} /><Skeleton height={420} radius={12} /></div></div>;

  const live = detail.page.status === 'published';
  const blocks = form.blocks;
  const update = (i: number, patch: Partial<PageBlock>) => set({ blocks: blocks.map((b, n) => (n === i ? ({ ...b, ...patch } as PageBlock) : b)) });
  const move = (i: number, by: number) => { const next = [...blocks]; const [b] = next.splice(i, 1); next.splice(i + by, 0, b); set({ blocks: next }); };
  const hasForm = blocks.some((b) => b.type === 'form');

  return (
    <div className="stack">
      <MarketingNav />
      <PageHead title={<span className={m.row}>{form.title || 'Untitled page'} <span className={`badge ${live ? 'active' : 'draft'}`}>{live ? 'Live' : 'Draft'}</span></span>}
        line={`${detail.page.views} views and ${detail.page.leads} sign-ups so far`}>
        <Link href="/saas/marketing/pages" className="button ghost">All pages</Link>
        {live && <a className="button" href={`/lp/${detail.page.slug}`} target="_blank" rel="noreferrer"><Icon name="external" size={14} /> Open</a>}
        {canEdit && <button className="ghost" onClick={remove} disabled={busy}>Delete</button>}
        {canEdit && <button onClick={() => run(() => save())} disabled={busy || !dirty}>{dirty ? 'Save' : 'Saved'}</button>}
        {canEdit && <button className="primary" onClick={() => publish(!live)} disabled={busy}>{live ? 'Take offline' : 'Publish'}</button>}
      </PageHead>

      <div className={m.editor}>
        <div className="stack">
          <section className="card">
            <h3 className={m.title}>Page</h3>
            <fieldset disabled={!canEdit} className={m.fields}>
              <label>Title<input value={form.title} maxLength={150} onChange={(e) => set({ title: e.target.value })} /></label>
              <label>Web address
                <div className={m.row}><span className="muted small">/lp/</span><input className={m.grow} value={form.slug} maxLength={60}
                  onChange={(e) => set({ slug: slugify(e.target.value) })} /></div>
              </label>
              <label>Description for search and link previews<input value={form.description} maxLength={300} onChange={(e) => set({ description: e.target.value })} /></label>
              <label>Thank-you message<input value={form.thanks} maxLength={500} placeholder="Thanks. We’ll be in touch soon." onChange={(e) => set({ thanks: e.target.value })} /></label>
              <label>Campaign tag<input value={form.utm_campaign} maxLength={100} placeholder="spring-offer" onChange={(e) => set({ utm_campaign: e.target.value })} />
                <span className={m.hint}>Used when a visitor arrives without utm tags in their link.</span></label>
            </fieldset>
          </section>

          <section className="card">
            <h3 className={m.title}>Content</h3>
            <div className={m.blocks}>
              {blocks.map((b, i) => (
                <div key={i} className={m.block}>
                  <div className={m.blockHead}>
                    <strong>{LABEL[b.type]}</strong>
                    {canEdit && <>
                      <button type="button" className="ghost small" onClick={() => move(i, -1)} disabled={i === 0}>Up</button>
                      <button type="button" className="ghost small" onClick={() => move(i, 1)} disabled={i === blocks.length - 1}>Down</button>
                      <button type="button" className="ghost small" aria-label="Remove block" onClick={() => set({ blocks: blocks.filter((_, n) => n !== i) })}><Icon name="x" size={14} /></button>
                    </>}
                  </div>
                  <fieldset disabled={!canEdit} className={m.fields}>
                    {b.type !== 'image' && (
                      <label>Heading<input value={b.heading || ''} maxLength={200} onChange={(e) => update(i, { heading: e.target.value })} />
                        {canEdit && <Suggest page={detail.page.id} kind="heading" current={b.heading || ''} onPick={(v) => update(i, { heading: v })} />}</label>
                    )}
                    {(b.type === 'hero' || b.type === 'text' || b.type === 'cta') && (
                      <label>Text<textarea rows={b.type === 'text' ? 5 : 3} value={b.text || ''} maxLength={5000} onChange={(e) => update(i, { text: e.target.value })} />
                        {canEdit && <Suggest page={detail.page.id} kind="text" current={b.text || ''} onPick={(v) => update(i, { text: v })} />}</label>
                    )}
                    {(b.type === 'hero' || b.type === 'image') && (
                      <label>Image address{b.type === 'hero' ? ' (optional)' : ''}<input value={b.image || ''} placeholder="https://..." onChange={(e) => update(i, { image: e.target.value })} /></label>
                    )}
                    {b.type === 'image' && <label>Describe the image<input value={b.alt || ''} maxLength={200} onChange={(e) => update(i, { alt: e.target.value })} /></label>}
                    {b.type === 'hero' && <label>Button<input value={b.button || ''} maxLength={60} placeholder="Leave empty for no button" onChange={(e) => update(i, { button: e.target.value })} />
                      <span className={m.hint}>Scrolls down to the form.</span>
                      {canEdit && <Suggest page={detail.page.id} kind="button" current={b.button || ''} onPick={(v) => update(i, { button: v })} />}</label>}
                    {b.type === 'cta' && <label>Button<input value={b.button || ''} maxLength={60} onChange={(e) => update(i, { button: e.target.value })} />
                      <span className={m.hint}>Scrolls down to the form.</span></label>}
                    {(b.type === 'features' || b.type === 'steps' || b.type === 'faq' || b.type === 'proof') && (
                      <Items kind={b.type} items={b.items || []} note={b.type === 'proof' ? b.text : undefined}
                        onChange={(items) => update(i, { items } as Partial<PageBlock>)} />
                    )}
                    {b.type === 'form' && <>
                      <div>
                        <span className="small">Ask for</span>
                        <div className={m.chips}>
                          {FORM_FIELDS.map((f) => {
                            const on = f.key === 'email' || b.fields.includes(f.key);
                            return <button key={f.key} type="button" aria-pressed={on} disabled={f.key === 'email'}
                              onClick={() => update(i, { fields: on ? b.fields.filter((x) => x !== f.key) : [...b.fields, f.key as FormField] })}>{f.label}</button>;
                          })}
                        </div>
                        <span className={m.hint}>Email is always asked for. Each sign-up becomes a lead in the CRM.</span>
                      </div>
                      <label>Button<input value={b.button || ''} maxLength={60} onChange={(e) => update(i, { button: e.target.value })} />
                        {canEdit && <Suggest page={detail.page.id} kind="button" current={b.button || ''} onPick={(v) => update(i, { button: v })} />}</label>
                      <label>Permission to email<input value={b.consent || ''} maxLength={300} onChange={(e) => update(i, { consent: e.target.value })} />
                        <span className={m.hint}>Shown with a tick box that starts unticked. Leave empty to not ask.</span></label>
                    </>}
                  </fieldset>
                </div>
              ))}
              {canEdit && (
                <div className={m.adders}>
                  <span className="muted small" style={{ alignSelf: 'center' }}>Add</span>
                  {(Object.keys(NEW_BLOCK) as PageBlock['type'][]).filter((t) => t !== 'form' || !hasForm).map((t) => (
                    <button key={t} type="button" className="small" onClick={() => set({ blocks: [...blocks, { ...NEW_BLOCK[t] } as PageBlock] })}><Icon name="plus" size={14} /> {LABEL[t]}</button>
                  ))}
                </div>
              )}
            </div>
          </section>

          <section className="card">
            <h3 className={m.title}>Recent sign-ups</h3>
            {detail.leads.length === 0 ? <p className="muted" style={{ margin: 0 }}>No sign-ups yet. Share the page to get the first one.</p> : (
              <div className="table-wrap"><table>
                <thead><tr><th>Lead</th><th>From</th><th>When</th></tr></thead>
                <tbody>{detail.leads.map((l) => (
                  <tr key={`${l.id}-${l.at}`}><td><Link href={`/saas/crm/lead/${l.id}`}><strong>{l.name}</strong></Link><div className="muted small">{l.email}</div></td>
                    <td>{l.utm_source || 'direct'}{l.utm_campaign ? <div className="muted small">{l.utm_campaign}</div> : null}</td><td>{dateTimeText(l.at)}</td></tr>
                ))}</tbody>
              </table></div>
            )}
            {detail.sources.length > 0 && (
              <div style={{ marginTop: 'var(--s-3)' }}>
                <h4 className="small muted" style={{ margin: '0 0 6px' }}>Where visitors came from</h4>
                <div className="table-wrap"><table>
                  <thead><tr><th>Source</th><th className="num">Visits</th><th className="num">Sign-ups</th></tr></thead>
                  <tbody>{detail.sources.map((s) => <tr key={s.source}><td>{s.source}</td><td className="num">{s.visits}</td><td className="num">{s.leads}</td></tr>)}</tbody>
                </table></div>
              </div>
            )}
          </section>
        </div>

        <div className={m.sticky}>
          <section className="card">
            <h3 className={m.title}>Preview <span className="muted small">The form here doesn’t send</span></h3>
            <div className={m.pageFrame}>
              <div className={m.urlBar}>/lp/{form.slug}</div>
              <LandingView page={{ title: form.title, description: form.description, blocks, thanks: form.thanks || 'Thanks. We’ll be in touch soon.', company: detail.company }} />
            </div>
          </section>
        </div>
      </div>
    </div>
  );
}
