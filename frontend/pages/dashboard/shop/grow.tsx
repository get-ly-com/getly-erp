import Link from 'next/link';
import { FormEvent, ReactNode, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import ShopNav, { Attention } from '@/components/ShopNav';
import Stat from '@/components/ui/Stat';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';

// Shop > Grow (migration 1550): the tools shops usually buy as separate plug-ins, in one place.
// Popups (welcome offer for first orders, spin the wheel, recent sales), chat (WhatsApp, FAQ bot, live chat),
// sharing (share buttons, share to unlock, Instagram posts), tracking tags and extra coupon rules.

export default function ShopGrow() {
  return <AppShell><GrowApp /></AppShell>;
}

type Code = { code: string; kind: string; value: number };
type Faq = { q: string; a: string; keywords?: string };
type Slice = { label: string; code: string; weight: string };
type Config = {
  chat?: { whatsapp?: string; whatsapp_message?: string; live_on?: boolean; bot_on?: boolean; greeting?: string; away?: string; side?: string; faqs?: Faq[] };
  welcome?: { on?: boolean; code?: string; headline?: string; line?: string; delay?: string | number };
  wheel?: { on?: boolean; title?: string; trigger?: string; delay?: string | number; segments?: Slice[] };
  proof?: { on?: boolean; hours?: string | number; delay?: string | number; online_only?: boolean };
  share?: { on?: boolean; networks?: string[]; unlock_on?: boolean; unlock_code?: string; unlock_line?: string };
  instagram?: { on?: boolean; handle?: string; posts?: string[] };
  tracking?: { ga4?: string; gtm?: string; meta_pixel?: string; tiktok_pixel?: string };
  recs?: { on?: boolean; title?: string };
};
type Lead = { email: string; source: string; prize: string | null; code: string | null; created_at: string };
type Data = { config: Config; shop: { name: string | null; slug: string | null; enabled: boolean; currency: string }; codes: Code[]; leads: Lead[]; lead_count: number; chat_waiting: number };
type Rule = { id: string; code: string; kind: string; value: number; active: boolean; first_order_only: boolean; min_items: number | null; emails: string[]; max_discount: number | null };

const TABS = [['popups', 'Popups'], ['chat', 'Chat'], ['social', 'Sharing and Instagram'], ['tracking', 'Tracking'], ['checkout', 'Checkout'], ['coupons', 'Coupon rules'], ['leads', 'Emails collected']] as const;
type Tab = typeof TABS[number][0];
const NETWORKS = [['whatsapp', 'WhatsApp'], ['facebook', 'Facebook'], ['x', 'X'], ['pinterest', 'Pinterest'], ['linkedin', 'LinkedIn'], ['telegram', 'Telegram'], ['email', 'Email'], ['copy', 'Copy link']];

function GrowApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [data, setData] = useState<Data | null>(null);
  const [cfg, setCfg] = useState<Config>({});
  const [tab, setTab] = useState<Tab>('popups');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const d = await rpc<Data>('commerce', 'shop_growth_get', {});
      setData(d);
      setCfg(d.config || {});
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const save = (keys: (keyof Config)[], done: string) => (e?: FormEvent) => {
    e?.preventDefault();
    run(async () => {
      try {
        const body: Record<string, unknown> = {};
        keys.forEach((k) => { body[k] = cfg[k] || {}; });
        const d = await rpc<Data>('commerce', 'shop_growth_save', { p_data: body });
        setData(d); setCfg(d.config || {});
        toast.success('Saved', { detail: done });
      } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
    });
  };
  const put = <K extends keyof Config>(k: K, patch: Partial<NonNullable<Config[K]>>) => setCfg((c) => ({ ...c, [k]: { ...(c[k] || {}), ...patch } }));

  const head = (
    <div className="page-head">
      <div>
        <h1>Grow your shop</h1>
        <p className="muted">Popups, chat, sharing, tracking and coupon rules for your web shop. Each one is off until you switch it on.</p>
      </div>
      {data?.shop.slug && <a className="button" href={`/shop/${data.shop.slug}`} target="_blank" rel="noreferrer">View shop</a>}
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Grow settings didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><ShopNav />{head}<SkeletonTable rows={4} columns={3} /></div>;

  const on = (x?: { on?: boolean }) => !!x?.on;
  const codeOptions = (value?: string) => (
    <>
      <option value="">Choose a code</option>
      {data.codes.map((c) => <option key={c.code} value={c.code}>{c.code} ({c.kind === 'percent' ? `${c.value}% off` : c.kind === 'fixed' ? `${data.shop.currency} ${c.value} off` : 'free shipping'})</option>)}
      {value && !data.codes.some((c) => c.code === value) && <option value={value}>{value} (not active)</option>}
    </>
  );
  const noCodes = data.codes.length === 0 && (
    <p className="notice">You need an active discount code first. <Link href="/dashboard/shop/discounts">Make one in Discounts</Link>.</p>
  );
  const saveBtn = (label = 'Save') => canEdit && <button type="submit" className="primary" disabled={busy}>{busy ? 'Saving...' : label}</button>;

  return (
    <div className="stack">
      <ShopNav />
      {head}
      {!data.shop.enabled && <p className="notice">Your web shop is closed, so none of this shows yet. <Link href="/dashboard/shop/settings">Open it in Settings</Link>.</p>}
      <Attention clear="Nothing needs you right now." items={[
        data.chat_waiting > 0 && { label: `${data.chat_waiting} ${data.chat_waiting === 1 ? 'chat is' : 'chats are'} waiting for a reply`, href: '/dashboard/shop/chat', cta: 'Reply', tone: 'warn' }
      ]} />
      <div className="stats">
        <Stat label="Emails collected" value={data.lead_count} note="From the welcome offer and the wheel" />
        <Stat label="Popups on" value={[cfg.welcome, cfg.wheel, cfg.proof].filter((x) => on(x)).length} note="Welcome offer, wheel, recent sales" />
        <Stat label="Chat" value={cfg.chat?.live_on ? 'Live' : cfg.chat?.bot_on ? 'Bot only' : cfg.chat?.whatsapp ? 'WhatsApp' : 'Off'} href="/dashboard/shop/chat" />
        <Stat label="Tracking tags" value={Object.values(cfg.tracking || {}).filter(Boolean).length} note="Google, Meta, TikTok" />
      </div>

      <div className="tabs" role="tablist" aria-label="Grow">
        {TABS.map(([key, label]) => (
          <button key={key} type="button" role="tab" aria-selected={tab === key} className={tab === key ? 'active' : ''} onClick={() => setTab(key)}>{label}</button>
        ))}
      </div>

      {tab === 'popups' && (
        <>
          <Card title="Welcome offer for first orders" line="A popup gives first-time shoppers a discount code in return for their email. People who have ordered before are told it is for first orders.">
            <form onSubmit={save(['welcome'], on(cfg.welcome) ? 'The welcome offer is on.' : 'The welcome offer is off.')} className="form-grid">
              <label className={s.inlineCheck} style={{ gridColumn: '1 / -1' }}><input type="checkbox" checked={on(cfg.welcome)} onChange={(e) => put('welcome', { on: e.target.checked })} disabled={!canEdit} /> Show the welcome offer</label>
              {noCodes}
              <label>Discount code<select value={cfg.welcome?.code || ''} onChange={(e) => put('welcome', { code: e.target.value })} disabled={!canEdit}>{codeOptions(cfg.welcome?.code)}</select></label>
              <label>Show after (seconds)<input type="number" min="0" max="999" value={cfg.welcome?.delay ?? 8} onChange={(e) => put('welcome', { delay: e.target.value })} disabled={!canEdit} /></label>
              <label style={{ gridColumn: '1 / -1' }}>Headline<input maxLength={120} value={cfg.welcome?.headline || ''} placeholder="Welcome! Here is something for your first order" onChange={(e) => put('welcome', { headline: e.target.value })} disabled={!canEdit} /></label>
              <label style={{ gridColumn: '1 / -1' }}>Line under it<input maxLength={300} value={cfg.welcome?.line || ''} placeholder="Leave your email and we’ll show your code" onChange={(e) => put('welcome', { line: e.target.value })} disabled={!canEdit} /></label>
              <p className="muted small" style={{ gridColumn: '1 / -1', margin: 0 }}>Tip: tick “First order only” for this code in Coupon rules, so it can’t be shared with returning customers.</p>
              <div>{saveBtn()}</div>
            </form>
          </Card>

          <WheelCard cfg={cfg} put={put} canEdit={canEdit} codeOptions={codeOptions} noCodes={noCodes} onSave={save(['wheel'], on(cfg.wheel) ? 'The wheel is on. It shows instead of the welcome offer.' : 'The wheel is off.')} saveBtn={saveBtn()} />

          <Card title="Recent sales popup" line="A small note in the corner: “Blue mug, bought in Dubai 12 minutes ago”. Only real orders, never names, never made up.">
            <form onSubmit={save(['proof'], on(cfg.proof) ? 'Recent sales show on your shop.' : 'Recent sales are off.')} className="form-grid">
              <label className={s.inlineCheck} style={{ gridColumn: '1 / -1' }}><input type="checkbox" checked={on(cfg.proof)} onChange={(e) => put('proof', { on: e.target.checked })} disabled={!canEdit} /> Show recent sales</label>
              <label>Sales from the last (hours)<input type="number" min="1" max="720" value={cfg.proof?.hours ?? 48} onChange={(e) => put('proof', { hours: e.target.value })} disabled={!canEdit} /></label>
              <label>First one after (seconds)<input type="number" min="3" max="120" value={cfg.proof?.delay ?? 10} onChange={(e) => put('proof', { delay: e.target.value })} disabled={!canEdit} /></label>
              <label className={s.inlineCheck} style={{ gridColumn: '1 / -1' }}><input type="checkbox" checked={!!cfg.proof?.online_only} onChange={(e) => put('proof', { online_only: e.target.checked })} disabled={!canEdit} /> Only web shop orders (leave out sales at the register)</label>
              <div>{saveBtn()}</div>
            </form>
          </Card>

          <Card title="Often bought together" line="On each product page and in the bag, worked out from your own orders: what people bought with it, then the same collection, then best sellers.">
            <form onSubmit={save(['recs'], 'Saved.')} className="form-grid">
              <label className={s.inlineCheck} style={{ gridColumn: '1 / -1' }}><input type="checkbox" checked={cfg.recs?.on !== false} onChange={(e) => put('recs', { on: e.target.checked })} disabled={!canEdit} /> Show suggestions</label>
              <label>Title<input maxLength={60} value={cfg.recs?.title || ''} placeholder="Often bought together" onChange={(e) => put('recs', { title: e.target.value })} disabled={!canEdit} /></label>
              <div>{saveBtn()}</div>
            </form>
          </Card>
        </>
      )}

      {tab === 'chat' && <ChatCard cfg={cfg} put={put} canEdit={canEdit} onSave={save(['chat'], 'Chat settings saved.')} saveBtn={saveBtn()} />}

      {tab === 'social' && (
        <>
          <Card title="Share buttons" line="Buttons on each product page to share it on WhatsApp, Facebook, X, Pinterest and more. Optionally give a discount code to people who share.">
            <form onSubmit={save(['share'], on(cfg.share) ? 'Share buttons are on.' : 'Share buttons are off.')} className="form-grid">
              <label className={s.inlineCheck} style={{ gridColumn: '1 / -1' }}><input type="checkbox" checked={on(cfg.share)} onChange={(e) => put('share', { on: e.target.checked })} disabled={!canEdit} /> Show share buttons</label>
              <fieldset style={{ gridColumn: '1 / -1', border: 0, padding: 0, margin: 0, display: 'flex', flexWrap: 'wrap', gap: 12 }}>
                <legend className="small" style={{ marginBottom: 6 }}>Where to share</legend>
                {NETWORKS.map(([k, label]) => {
                  const list = cfg.share?.networks || ['whatsapp', 'facebook', 'x', 'pinterest', 'email', 'copy'];
                  return <label key={k} className={s.inlineCheck}><input type="checkbox" checked={list.includes(k)} disabled={!canEdit}
                    onChange={(e) => put('share', { networks: e.target.checked ? [...list, k] : list.filter((x) => x !== k) })} /> {label}</label>;
                })}
              </fieldset>
              <label className={s.inlineCheck} style={{ gridColumn: '1 / -1' }}><input type="checkbox" checked={!!cfg.share?.unlock_on} onChange={(e) => put('share', { unlock_on: e.target.checked })} disabled={!canEdit} /> Share to unlock a discount</label>
              {cfg.share?.unlock_on && <>
                {noCodes}
                <label>Code to unlock<select value={cfg.share?.unlock_code || ''} onChange={(e) => put('share', { unlock_code: e.target.value })} disabled={!canEdit}>{codeOptions(cfg.share?.unlock_code)}</select></label>
                <label>Line above the buttons<input maxLength={150} value={cfg.share?.unlock_line || ''} placeholder="Share this with a friend and get 10% off" onChange={(e) => put('share', { unlock_line: e.target.value })} disabled={!canEdit} /></label>
              </>}
              <div>{saveBtn()}</div>
            </form>
          </Card>
          <Card title="Instagram posts" line="Show up to 12 of your Instagram posts or reels at the bottom of your shop’s home page. Paste the link of each post.">
            <form onSubmit={save(['instagram'], on(cfg.instagram) ? 'Instagram posts show on your shop.' : 'Instagram posts are off.')} className="form-grid">
              <label className={s.inlineCheck} style={{ gridColumn: '1 / -1' }}><input type="checkbox" checked={on(cfg.instagram)} onChange={(e) => put('instagram', { on: e.target.checked })} disabled={!canEdit} /> Show Instagram posts</label>
              <label>Instagram name<input maxLength={31} value={cfg.instagram?.handle || ''} placeholder="@myshop" onChange={(e) => put('instagram', { handle: e.target.value })} disabled={!canEdit} /></label>
              <label style={{ gridColumn: '1 / -1' }}>Post links, one per line
                <textarea rows={5} value={(cfg.instagram?.posts || []).join('\n')} placeholder="https://www.instagram.com/p/ABC123/" disabled={!canEdit}
                  onChange={(e) => put('instagram', { posts: e.target.value.split(/\s+/).map((x) => x.trim()).filter(Boolean) })} />
              </label>
              <div>{saveBtn()}</div>
            </form>
          </Card>
        </>
      )}

      {tab === 'tracking' && (
        <Card title="Analytics and ad tags" line="Paste the IDs from Google and your ad accounts. Your shop then sends page views, product views, add to bag, checkout and purchases with their value.">
          <form onSubmit={save(['tracking'], 'Tracking tags saved. They start on the next page a shopper opens.')} className="form-grid">
            <label>Google Analytics 4 ID<input value={cfg.tracking?.ga4 || ''} placeholder="G-ABC123XYZ" onChange={(e) => put('tracking', { ga4: e.target.value.trim().toUpperCase() })} disabled={!canEdit} /></label>
            <label>Google Tag Manager ID<input value={cfg.tracking?.gtm || ''} placeholder="GTM-ABC1234" onChange={(e) => put('tracking', { gtm: e.target.value.trim().toUpperCase() })} disabled={!canEdit} /></label>
            <label>Meta (Facebook) pixel ID<input inputMode="numeric" value={cfg.tracking?.meta_pixel || ''} placeholder="123456789012345" onChange={(e) => put('tracking', { meta_pixel: e.target.value.trim() })} disabled={!canEdit} /></label>
            <label>TikTok pixel ID<input value={cfg.tracking?.tiktok_pixel || ''} placeholder="C1ABCDEF2GHIJK3LMNOP" onChange={(e) => put('tracking', { tiktok_pixel: e.target.value.trim().toUpperCase() })} disabled={!canEdit} /></label>
            <p className="muted small" style={{ gridColumn: '1 / -1', margin: 0 }}>Where shoppers must agree to tracking (for example the EU and UK), tell them in your shop’s about text or privacy page. Search engine titles and the Google preview are on the <Link href="/dashboard/shop/seo">SEO</Link> page.</p>
            <div>{saveBtn()}</div>
          </form>
        </Card>
      )}

      {tab === 'checkout' && <AddressSettings canEdit={canEdit} />}
      {tab === 'coupons' && <CouponRules canEdit={canEdit} currency={data.shop.currency} />}

      {tab === 'leads' && (
        <Card title={`Emails collected (${data.lead_count})`} line="Shoppers who left their email for the welcome offer or the wheel. They agreed to get the code and news from your shop.">
          {data.leads.length === 0 ? <EmptyState compact icon="mail" title="No emails yet" line="Switch on the welcome offer or the wheel in Popups." /> : (
            <>
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Email</th><th>From</th><th>Prize</th><th>When</th></tr></thead>
                  <tbody>
                    {data.leads.map((l) => (
                      <tr key={`${l.email}-${l.source}`}>
                        <td>{l.email}</td><td>{l.source === 'wheel' ? 'Wheel' : 'Welcome offer'}</td>
                        <td>{l.prize || ''}{l.code ? <span className="muted small"> · {l.code}</span> : ''}</td>
                        <td>{new Date(l.created_at).toLocaleString()}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
              <div><button type="button" onClick={() => downloadCsv(data.leads)}>Download as CSV</button></div>
            </>
          )}
        </Card>
      )}
    </div>
  );
}

function downloadCsv(leads: Lead[]) {
  const esc = (v: string) => `"${String(v ?? '').replace(/"/g, '""')}"`;
  const rows = [['email', 'source', 'prize', 'code', 'created_at'], ...leads.map((l) => [l.email, l.source, l.prize || '', l.code || '', l.created_at])];
  const blob = new Blob([rows.map((r) => r.map(esc).join(',')).join('\n')], { type: 'text/csv' });
  const a = document.createElement('a');
  a.href = URL.createObjectURL(blob);
  a.download = 'shop-emails.csv';
  a.click();
  URL.revokeObjectURL(a.href);
}

function Card({ title, line, children }: { title: string; line?: string; children: ReactNode }) {
  return (
    <section className="card stack">
      <div>
        <h2 style={{ margin: 0, fontSize: 18 }}>{title}</h2>
        {line && <p className="muted" style={{ margin: '4px 0 0' }}>{line}</p>}
      </div>
      {children}
    </section>
  );
}

type Put = <K extends keyof Config>(k: K, patch: Partial<NonNullable<Config[K]>>) => void;

function WheelCard({ cfg, put, canEdit, codeOptions, noCodes, onSave, saveBtn }: {
  cfg: Config; put: Put; canEdit: boolean; codeOptions: (v?: string) => ReactNode; noCodes: ReactNode; onSave: (e?: FormEvent) => void; saveBtn: ReactNode;
}) {
  const segs: Slice[] = cfg.wheel?.segments?.length ? cfg.wheel.segments : [
    { label: '10% off', code: '', weight: '30' }, { label: 'No luck', code: '', weight: '40' }, { label: 'Free shipping', code: '', weight: '20' }, { label: '20% off', code: '', weight: '10' }
  ];
  const setSeg = (i: number, patch: Partial<Slice>) => put('wheel', { segments: segs.map((x, n) => (n === i ? { ...x, ...patch } : x)) });
  const total = segs.reduce((sum, x) => sum + (Number(x.weight) || 0), 0);
  return (
    <Card title="Spin the wheel" line="Shoppers leave their email and spin for a prize. You set each slice’s chance; the server picks the result, one spin per email. When on, it shows instead of the welcome offer.">
      <form onSubmit={onSave} className="stack">
        <label className={s.inlineCheck}><input type="checkbox" checked={!!cfg.wheel?.on} onChange={(e) => put('wheel', { on: e.target.checked, segments: segs })} disabled={!canEdit} /> Show the wheel</label>
        {noCodes}
        <div className="form-grid">
          <label>Title<input maxLength={120} value={cfg.wheel?.title || ''} placeholder="Spin to win a discount" onChange={(e) => put('wheel', { title: e.target.value })} disabled={!canEdit} /></label>
          <label>When to show it<select value={cfg.wheel?.trigger || 'delay'} onChange={(e) => put('wheel', { trigger: e.target.value })} disabled={!canEdit}>
            <option value="delay">After some seconds</option><option value="exit">When they move to leave (desktop)</option>
          </select></label>
          <label>Seconds<input type="number" min="0" max="999" value={cfg.wheel?.delay ?? 15} onChange={(e) => put('wheel', { delay: e.target.value })} disabled={!canEdit} /></label>
        </div>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Slice label</th><th>Prize code</th><th>Chance</th><th /></tr></thead>
            <tbody>
              {segs.map((x, i) => (
                <tr key={i}>
                  <td><input aria-label={`Slice ${i + 1} label`} maxLength={30} value={x.label} onChange={(e) => setSeg(i, { label: e.target.value })} disabled={!canEdit} /></td>
                  <td><select aria-label={`Slice ${i + 1} code`} value={x.code} onChange={(e) => setSeg(i, { code: e.target.value })} disabled={!canEdit}>{codeOptions(x.code)}</select>
                    {!x.code && <div className="muted small">No prize</div>}</td>
                  <td><input aria-label={`Slice ${i + 1} chance`} type="number" min="0" max="999" style={{ width: 90 }} value={x.weight} onChange={(e) => setSeg(i, { weight: e.target.value })} disabled={!canEdit} />
                    <div className="muted small">{total ? `${Math.round(((Number(x.weight) || 0) / total) * 100)}%` : ''}</div></td>
                  <td>{canEdit && segs.length > 2 && <button type="button" onClick={() => put('wheel', { segments: segs.filter((_, n) => n !== i) })}>Remove</button>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
          {canEdit && segs.length < 8 && <button type="button" onClick={() => put('wheel', { segments: [...segs, { label: 'New prize', code: '', weight: '10' }] })}>Add a slice</button>}
          {saveBtn}
        </div>
      </form>
    </Card>
  );
}

function ChatCard({ cfg, put, canEdit, onSave, saveBtn }: { cfg: Config; put: Put; canEdit: boolean; onSave: (e?: FormEvent) => void; saveBtn: ReactNode }) {
  const faqs = cfg.chat?.faqs || [];
  const setFaq = (i: number, patch: Partial<Faq>) => put('chat', { faqs: faqs.map((x, n) => (n === i ? { ...x, ...patch } : x)) });
  return (
    <form onSubmit={onSave} className="stack">
      <Card title="WhatsApp button" line="A button that opens a WhatsApp chat with your business number. With live chat or the bot on, WhatsApp shows as a link inside the chat.">
        <div className="form-grid">
          <label>WhatsApp number with country code<input inputMode="tel" value={cfg.chat?.whatsapp || ''} placeholder="971501234567" onChange={(e) => put('chat', { whatsapp: e.target.value })} disabled={!canEdit} /></label>
          <label>Opening message<input maxLength={300} value={cfg.chat?.whatsapp_message || ''} placeholder="Hi, I have a question about your shop" onChange={(e) => put('chat', { whatsapp_message: e.target.value })} disabled={!canEdit} /></label>
          <label>Button side<select value={cfg.chat?.side || 'right'} onChange={(e) => put('chat', { side: e.target.value })} disabled={!canEdit}><option value="right">Bottom right</option><option value="left">Bottom left</option></select></label>
        </div>
      </Card>
      <Card title="Live chat" line="Shoppers chat with you from any page of your shop. You answer from Shop > Live chat; they see your reply while the shop is open.">
        <div className="form-grid">
          <label className={s.inlineCheck} style={{ gridColumn: '1 / -1' }}><input type="checkbox" checked={!!cfg.chat?.live_on} onChange={(e) => put('chat', { live_on: e.target.checked })} disabled={!canEdit} /> Turn on live chat</label>
          <label style={{ gridColumn: '1 / -1' }}>Greeting<input maxLength={300} value={cfg.chat?.greeting || ''} placeholder="Hi! How can we help?" onChange={(e) => put('chat', { greeting: e.target.value })} disabled={!canEdit} /></label>
        </div>
      </Card>
      <Card title="Answer bot" line="Answers common questions straight away by matching the shopper’s words with your questions and keywords. No AI: it only ever says the answers you write here.">
        <label className={s.inlineCheck}><input type="checkbox" checked={!!cfg.chat?.bot_on} onChange={(e) => put('chat', { bot_on: e.target.checked })} disabled={!canEdit} /> Turn on the answer bot</label>
        <label>When it has no answer and live chat is off<input maxLength={300} value={cfg.chat?.away || ''} placeholder="Thanks for your message. We will get back to you soon." onChange={(e) => put('chat', { away: e.target.value })} disabled={!canEdit} /></label>
        {faqs.length === 0 && <p className="muted small" style={{ margin: 0 }}>Add the questions shoppers ask most: delivery times, returns, sizes, payment.</p>}
        {faqs.map((f, i) => (
          <div key={i} className="form-grid" style={{ borderTop: '1px solid var(--border)', paddingTop: 12 }}>
            <label>Question<input maxLength={200} value={f.q} onChange={(e) => setFaq(i, { q: e.target.value })} disabled={!canEdit} placeholder="How long does delivery take?" /></label>
            <label>Extra keywords<input maxLength={300} value={f.keywords || ''} onChange={(e) => setFaq(i, { keywords: e.target.value })} disabled={!canEdit} placeholder="shipping arrive days courier" /></label>
            <label style={{ gridColumn: '1 / -1' }}>Answer<textarea rows={2} maxLength={1000} value={f.a} onChange={(e) => setFaq(i, { a: e.target.value })} disabled={!canEdit} /></label>
            {canEdit && <div><button type="button" onClick={() => put('chat', { faqs: faqs.filter((_, n) => n !== i) })}>Remove</button></div>}
          </div>
        ))}
        {canEdit && faqs.length < 40 && <div><button type="button" onClick={() => put('chat', { faqs: [...faqs, { q: '', a: '', keywords: '' }] })}>Add a question</button></div>}
      </Card>
      <div>{saveBtn}</div>
    </form>
  );
}

function CouponRules({ canEdit, currency }: { canEdit: boolean; currency: string }) {
  const [rules, setRules] = useState<Rule[] | null>(null);
  const [edit, setEdit] = useState<Record<string, { first_order_only: boolean; min_items: string; emails: string; max_discount: string }>>({});
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const load = useCallback(async () => {
    try {
      const r = await rpc<Rule[]>('commerce', 'coupon_rules_list', {});
      setRules(r || []);
      setEdit(Object.fromEntries((r || []).map((x) => [x.id, { first_order_only: x.first_order_only, min_items: x.min_items ? String(x.min_items) : '', emails: (x.emails || []).join('\n'), max_discount: x.max_discount ? String(x.max_discount) : '' }])));
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);
  if (error) return <ErrorNotice title="Codes didn’t load" message={error} onRetry={load} />;
  if (!rules) return <SkeletonTable rows={3} columns={4} />;
  if (!rules.length) return <EmptyState icon="tag" title="No discount codes yet" line="Make a code in Discounts, then add rules to it here." action={{ label: 'Discounts', href: '/dashboard/shop/discounts' }} />;
  const saveOne = (id: string) => run(async () => {
    const e = edit[id];
    try {
      await rpc('commerce', 'coupon_rules_save', { p_id: id, p_data: { first_order_only: e.first_order_only, min_items: e.min_items, max_discount: e.max_discount, emails: e.emails.split(/[\s,;]+/).filter(Boolean) } });
      toast.success('Rules saved');
      load();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });
  return (
    <Card title="Extra rules for discount codes" line="On top of the dates, limits and minimum spend set in Discounts: first order only, a minimum number of items, only named customers, and a cap on the discount.">
      {rules.map((r) => {
        const e = edit[r.id];
        if (!e) return null;
        const set = (patch: Partial<typeof e>) => setEdit((x) => ({ ...x, [r.id]: { ...e, ...patch } }));
        return (
          <form key={r.id} className="form-grid" style={{ borderTop: '1px solid var(--border)', paddingTop: 12 }} onSubmit={(ev) => { ev.preventDefault(); saveOne(r.id); }}>
            <div style={{ gridColumn: '1 / -1' }}>
              <strong>{r.code}</strong> <span className="muted small">{r.kind === 'percent' ? `${r.value}% off` : r.kind === 'fixed' ? `${currency} ${r.value} off` : 'Free shipping'}{r.active ? '' : ' · not active'}</span>
            </div>
            <label className={s.inlineCheck}><input type="checkbox" checked={e.first_order_only} onChange={(x) => set({ first_order_only: x.target.checked })} disabled={!canEdit} /> First order only</label>
            <label>Minimum items in the bag<input type="number" min="0" max="999" value={e.min_items} onChange={(x) => set({ min_items: x.target.value })} disabled={!canEdit} placeholder="Any" /></label>
            {r.kind === 'percent' && <label>Most it can take off ({currency})<input type="number" min="0" step="0.01" value={e.max_discount} onChange={(x) => set({ max_discount: x.target.value })} disabled={!canEdit} placeholder="No cap" /></label>}
            <label style={{ gridColumn: '1 / -1' }}>Only for these customers (emails, one per line)<textarea rows={2} value={e.emails} onChange={(x) => set({ emails: x.target.value })} disabled={!canEdit} placeholder="Leave empty for everyone" /></label>
            {canEdit && <div><button type="submit" disabled={busy}>Save {r.code}</button></div>}
          </form>
        );
      })}
    </Card>
  );
}

function AddressSettings({ canEdit }: { canEdit: boolean }) {
  const [state, setState] = useState<{ provider: 'off' | 'osm' | 'google'; has_key: boolean } | null>(null);
  const [provider, setProvider] = useState<'off' | 'osm' | 'google'>('off');
  const [key, setKey] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const load = useCallback(async () => {
    try { const d = await rpc<any>('commerce', 'address_settings_get', {}); setState(d); setProvider(d.provider); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);
  if (error) return <ErrorNotice title="Checkout settings didn’t load" message={error} onRetry={load} />;
  if (!state) return <SkeletonTable rows={2} columns={2} />;
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const d = await rpc<any>('commerce', 'address_settings_save', { p_provider: provider, p_key: key.trim() || null });
        setState(d); setKey('');
        toast.success('Saved', { detail: provider === 'off' ? 'Address suggestions are off.' : 'Shoppers now see address suggestions as they type their street.' });
      } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
    });
  };
  return (
    <Card title="Address suggestions at checkout" line="As shoppers type their street, matching addresses appear. Picking one fills in the street, town, postcode and country, so fewer parcels go to wrong addresses.">
      <form onSubmit={save} className="stack">
        <label className={s.inlineCheck}><input type="radio" name="addr" checked={provider === 'off'} onChange={() => setProvider('off')} disabled={!canEdit} /> Off</label>
        <label className={s.inlineCheck}><input type="radio" name="addr" checked={provider === 'osm'} onChange={() => setProvider('osm')} disabled={!canEdit} /> Free, from OpenStreetMap (good in most cities; best for small and medium shops)</label>
        <label className={s.inlineCheck}><input type="radio" name="addr" checked={provider === 'google'} onChange={() => setProvider('google')} disabled={!canEdit} /> Google, with your own Google Maps key (most complete; Google bills your account)</label>
        {provider === 'google' && (
          <div className="form-grid">
            <label style={{ gridColumn: '1 / -1' }}>Google API key
              <input type="password" autoComplete="off" value={key} onChange={(e) => setKey(e.target.value)} placeholder={state.has_key ? 'Saved. Type a new key to replace it' : 'AIza…'} disabled={!canEdit} />
            </label>
            <p className="muted small" style={{ gridColumn: '1 / -1', margin: 0 }}>In Google Cloud, turn on “Places API (New)” and make an API key limited to that API. The key is kept in the vault and only used by our server, never shown to shoppers.</p>
          </div>
        )}
        {canEdit && <div><button type="submit" className="primary" disabled={busy}>{busy ? 'Saving...' : 'Save'}</button></div>}
      </form>
    </Card>
  );
}
