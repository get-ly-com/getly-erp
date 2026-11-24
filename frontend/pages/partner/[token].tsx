import Head from 'next/head';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import { formatDate, money } from '@/lib/api';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import p from '@/styles/public.module.css';
import s from '@/styles/partners.module.css';

const TOKEN = /^[0-9a-f]{64}$/;

const STATUS: Record<string, [string, string]> = {
  pending: ['pending', 'Under review'],
  approved: ['approved', 'Approved'],
  won: ['won', 'Won'],
  lost: ['lost', 'Lost'],
  rejected: ['rejected', 'Not approved'],
  open: ['open', 'Being prepared'],
  paid: ['paid', 'Paid']
};
const KIND: Record<string, string> = { reseller: 'Reseller', referral: 'Referral partner', agency: 'Agency' };

// Public: a partner opens this from the private link the company sent them. No sign-in, no company switching.
async function call<T>(name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await getSupabase().schema('market').rpc(name, args);
  if (error) throw new Error(error.code === 'P0001' ? error.message : 'Something went wrong. Please try again.');
  return data as T;
}

export default function PartnerPortal() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [info, setInfo] = useState<any>(null);
  const [missing, setMissing] = useState('');

  const load = async () => {
    try {
      setInfo(await call('portal', { p_token: token }));
      setMissing('');
    } catch (err: any) {
      setMissing(err.message);
    }
  };
  useEffect(() => {
    if (!router.isReady) return;
    if (!TOKEN.test(token)) { setMissing('This partner link is not available'); return; }
    load();
  }, [router.isReady, token]); // eslint-disable-line react-hooks/exhaustive-deps

  const cur = info?.currency;
  const badge = (status: string) => {
    const [tone, label] = STATUS[status] || ['', status];
    return <span className={`badge ${tone}`}>{label}</span>;
  };

  return (
    <div className={p.page}>
      <Head><title>{info ? `Partner portal | ${info.company}` : 'Partner portal'}</title><meta name="robots" content="noindex" /></Head>
      <div className={p.wrap}>
        {missing && (
          <div className={`${p.panel} ${p.message}`} style={{ maxWidth: 520, margin: '0 auto' }}>
            <div className="empty-state is-compact">
              <div className="empty-art" aria-hidden="true"><span className="empty-ring" /><Icon name="crm" size={20} /></div>
              <h3>{missing}</h3>
              <p>The link may have been replaced with a new one. Please ask the company that sent it to you.</p>
            </div>
          </div>
        )}

        {!missing && !info && (
          <div className={p.panel} role="status" aria-label="Loading">
            <div className={s.portalSection}><Skeleton width="30%" height={14} /><Skeleton height={64} radius={12} /><Skeleton height={140} radius={12} /></div>
          </div>
        )}

        {info && (
          <>
            <div className={p.brand}>
              <div className={p.logo} aria-hidden="true">{(info.company || '?').trim().charAt(0).toUpperCase()}</div>
              <div>
                <div className={p.brandName}>{info.company} partner portal</div>
                <div className={p.brandLine}>
                  {info.partner.name} · {KIND[info.partner.kind]}{info.partner.tier ? ` · ${info.partner.tier}` : ''} · {Number(info.partner.commission_pct)}%
                  {info.partner.commission_basis === 'deal' ? ' of each won deal' : ' of paid invoices'}
                </div>
              </div>
            </div>

            <div className={p.panel}>
              <section className={s.portalSection}>
                <div className={s.portalStats}>
                  <div className={s.portalStat}><span>Earned this year</span><strong>{money(info.earned_year, cur)}</strong></div>
                  <div className={s.portalStat}><span>Earned in all</span><strong>{money(info.earned, cur)}</strong></div>
                  <div className={s.portalStat}><span>Paid to you</span><strong>{money(info.paid, cur)}</strong></div>
                </div>
              </section>

              <LeadsForYou token={token} company={info.company} />

              {info.can_register ? <RegisterDeal token={token} days={info.protection_days} company={info.company} onDone={load} /> : (
                <section className={s.portalSection}><p className="notice" style={{ margin: 0 }}>Registering new deals is paused for your account. Please contact {info.company}.</p></section>
              )}

              <section className={s.portalSection}>
                <h2>Your registered deals</h2>
                {info.registrations.length === 0 ? <p className="muted" style={{ margin: 0 }}>Nothing registered yet. Register your first deal above.</p> : (
                  <div className={s.tableScroll}>
                    <table>
                      <thead><tr><th>Customer</th><th className="num">Value</th><th>Registered</th><th>Status</th></tr></thead>
                      <tbody>
                        {info.registrations.map((r: any) => (
                          <tr key={r.id}>
                            <td className="wrap"><strong>{r.company_name}</strong><div className={s.sub}>{r.title}</div>{r.reason && <div className={s.sub}>{r.reason}</div>}</td>
                            <td className="num">{r.value !== null ? money(r.value, cur) : '—'}</td>
                            <td>{formatDate(r.created_at)}</td>
                            <td>{badge(r.status)}{r.status === 'approved' && r.expires_on && <div className={s.sub}>Yours until {formatDate(r.expires_on)}</div>}</td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </div>
                )}
              </section>

              {info.affiliate?.links?.length > 0 && (
                <section className={s.portalSection}>
                  <h2>Your affiliate links</h2>
                  <p className="muted" style={{ margin: 0 }}>A click counts for {info.affiliate.cookie_days} days. Sales earn commission {info.affiliate.hold_days ? `${info.affiliate.hold_days} days after they are paid, if not refunded` : 'once they are paid'}.</p>
                  <div className={s.tableScroll}>
                    <table>
                      <thead><tr><th>Link</th><th className="num">Clicks</th><th className="num">Sales</th><th className="num">Rate</th><th className="num">Earned</th></tr></thead>
                      <tbody>
                        {info.affiliate.links.map((l: any) => (
                          <tr key={l.code}>
                            <td>{l.name}<div className={s.sub}>{typeof window !== 'undefined' ? window.location.origin : ''}/api/a/{l.code}{l.coupon ? ` · coupon ${l.coupon}` : ''}</div></td>
                            <td className="num">{Number(l.clicks).toLocaleString()}</td>
                            <td className="num">{l.sales}{l.pending > 0 && <div className={s.sub}>{l.pending} in hold</div>}</td>
                            <td className="num">{Number(l.rate).toLocaleString(undefined, { maximumFractionDigits: 2 })}%</td>
                            <td className="num"><strong>{money(l.commission, cur)}</strong></td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </div>
                </section>
              )}

              <section className={s.portalSection}>
                <h2>Commission earned</h2>
                {info.commissions.length === 0 ? <p className="muted" style={{ margin: 0 }}>Commission shows here as your customers pay.</p> : (
                  <div className={s.tableScroll}>
                    <table>
                      <thead><tr><th>Date</th><th>Customer</th><th className="num">Sales</th><th className="num">Rate</th><th className="num">Commission</th><th>Statement</th></tr></thead>
                      <tbody>
                        {info.commissions.map((c: any, i: number) => (
                          <tr key={i}>
                            <td>{formatDate(c.earned_on)}</td>
                            <td>{c.company_name}{c.basis === 'deal' && <div className={s.sub}>Won deal</div>}</td>
                            <td className="num">{money(c.base_amount, cur)}</td>
                            <td className="num">{Number(c.commission_pct).toLocaleString(undefined, { maximumFractionDigits: 2 })}%</td>
                            <td className="num"><strong>{money(c.amount, cur)}</strong></td>
                            <td>{c.statement || <span className="muted">Next statement</span>}</td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </div>
                )}
              </section>

              {info.statements.length > 0 && (
                <section className={s.portalSection}>
                  <h2>Statements</h2>
                  <div className={s.tableScroll}>
                    <table>
                      <thead><tr><th>Statement</th><th>Period</th><th className="num">Total</th><th>Status</th></tr></thead>
                      <tbody>
                        {info.statements.map((x: any) => (
                          <tr key={x.number}>
                            <td><strong>{x.number}</strong></td>
                            <td>{formatDate(x.period_start)} to {formatDate(x.period_end)}</td>
                            <td className="num">{money(x.total, x.currency)}</td>
                            <td>{badge(x.status)}</td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </div>
                </section>
              )}
            </div>
            <p className={p.foot}>Private link for {info.partner.name}. Please don’t share it.</p>
          </>
        )}
      </div>
    </div>
  );
}

function RegisterDeal({ token, days, company, onDone }: { token: string; days: number; company: string; onDone: () => void }) {
  const empty = { company_name: '', title: '', value: '', expected_close: '', contact_name: '', contact_email: '', contact_phone: '', notes: '' };
  const [open, setOpen] = useState(false);
  const [form, setForm] = useState(empty);
  const [error, setError] = useState('');
  const [sent, setSent] = useState('');
  const set = (key: string, value: string) => setForm((current) => ({ ...current, [key]: value }));
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await call('portal_register', { p_token: token, p_data: form });
        setSent(form.company_name);
        setForm(empty);
        setOpen(false);
        setError('');
        onDone();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <section className={s.portalSection}>
      <div className={s.cardHead} style={{ marginBottom: 0 }}>
        <h2>Register a deal</h2>
        {!open && <button className="primary" onClick={() => { setOpen(true); setSent(''); }}><Icon name="plus" size={16} /> Register a deal</button>}
      </div>
      {sent && !open && <p className="notice" style={{ margin: 0 }}>Thanks. {sent} is registered and {company} will review it soon. You can follow it below.</p>}
      {!open && !sent && <p className="muted" style={{ margin: 0 }}>Tell {company} about a customer you’re working with. Once approved, the deal is yours for {days} days and you earn commission when they pay.</p>}
      {open && (
        <form onSubmit={submit}>
          <div className="form-grid">
            <label>Customer company<input required maxLength={200} value={form.company_name} onChange={(e) => set('company_name', e.target.value)} /></label>
            <label>What they want<input maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} placeholder="e.g. Coffee for 3 offices" /></label>
            <label>Expected value<input type="number" min="0" step="0.01" value={form.value} onChange={(e) => set('value', e.target.value)} /></label>
            <label>Expected close<input type="date" value={form.expected_close} onChange={(e) => set('expected_close', e.target.value)} /></label>
            <label>Contact name<input maxLength={160} value={form.contact_name} onChange={(e) => set('contact_name', e.target.value)} /></label>
            <label>Contact email<input type="email" maxLength={254} value={form.contact_email} onChange={(e) => set('contact_email', e.target.value)} /></label>
            <label>Contact phone<input type="tel" maxLength={40} value={form.contact_phone} onChange={(e) => set('contact_phone', e.target.value)} /></label>
            <label style={{ gridColumn: '1 / -1' }}>Anything else<textarea rows={3} maxLength={2000} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
          </div>
          {error && <p className="error">{error}</p>}
          <div className="form-actions">
            <button className="primary" disabled={busy}>Register deal</button>
            <button type="button" onClick={() => setOpen(false)}>Cancel</button>
          </div>
        </form>
      )}
    </section>
  );
}

const LEAD_STATUS: Record<string, [string, string]> = {
  offered: ['pending', 'Waiting for you'],
  accepted: ['approved', 'You’re working it'],
  won: ['won', 'Won'],
  lost: ['lost', 'Lost']
};

const hoursLeft = (until: string) => {
  const ms = new Date(until).getTime() - Date.now();
  if (ms <= 0) return 'Time is up';
  const hours = Math.round(ms / 3600000);
  if (hours < 1) return 'Answer within the hour';
  if (hours < 48) return `Answer within ${hours} ${hours === 1 ? 'hour' : 'hours'}`;
  return `Answer within ${Math.round(hours / 24)} days`;
};

function LeadsForYou({ token, company }: { token: string; company: string }) {
  const [leads, setLeads] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [declining, setDeclining] = useState<string | null>(null);
  const [updating, setUpdating] = useState<string | null>(null);
  const [text, setText] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setLeads(await call<any[]>('portal_leads', { p_token: token }));
    } catch {
      setLeads([]);
    }
  };
  useEffect(() => { load(); }, [token]); // eslint-disable-line react-hooks/exhaustive-deps

  const act = (fn: () => Promise<unknown>) => run(async () => {
    try {
      await fn();
      setDeclining(null);
      setUpdating(null);
      setText('');
      setError('');
      await load();
    } catch (err: any) {
      setError(err.message);
      await load();
    }
  });
  const respond = (id: string, accept: boolean) => act(() => call('portal_lead_respond', { p_token: token, p_share: id, p_accept: accept, p_reason: accept ? null : text }));
  const post = (id: string, status: string | null) => act(() => call('portal_lead_update', { p_token: token, p_share: id, p_status: status, p_note: text }));

  if (!leads || leads.length === 0) return null;
  const waiting = leads.filter((l) => l.status === 'offered').length;

  return (
    <section className={s.portalSection}>
      <h2>Leads for you{waiting > 0 && <> <span className="count-pill">{waiting}</span></>}</h2>
      <p className="muted" style={{ margin: 0 }}>{company} would like you to follow up these customers. Accept to see their contact details, or decline so they can go to someone else.</p>
      {error && <p className="error">{error}</p>}
      <div style={{ display: 'grid', gap: 12 }}>
        {leads.map((l) => {
          const [tone, label] = LEAD_STATUS[l.status] || ['', l.status];
          return (
            <div key={l.id} className="card" style={{ margin: 0 }}>
              <div className={s.cardHead} style={{ marginBottom: 4 }}>
                <div>
                  <strong>{l.name}</strong>{l.company_name && <span className={s.sub}> · {l.company_name}</span>}
                  {l.job_title && <div className={s.sub}>{l.job_title}</div>}
                </div>
                <span className={`badge ${tone}`}>{label}</span>
              </div>
              {l.notes && <p style={{ margin: '4px 0' }}>{l.notes}</p>}
              {(l.email || l.phone) && (
                <p className={s.sub} style={{ margin: '4px 0' }}>
                  {l.email && <a href={`mailto:${l.email}`}>{l.email}</a>}{l.email && l.phone ? ' · ' : ''}{l.phone && <a href={`tel:${l.phone}`}>{l.phone}</a>}
                </p>
              )}
              <div className={s.sub}>Offered {formatDate(l.offered_at)}{l.status === 'offered' ? ` · ${hoursLeft(l.respond_by)}` : ''}</div>

              {l.status === 'offered' && declining !== l.id && (
                <div className="form-actions">
                  <button className="primary" disabled={busy} onClick={() => respond(l.id, true)}>Accept</button>
                  <button disabled={busy} onClick={() => { setDeclining(l.id); setText(''); }}>Decline</button>
                </div>
              )}
              {declining === l.id && (
                <form onSubmit={(e: FormEvent) => { e.preventDefault(); respond(l.id, false); }}>
                  <label style={{ display: 'grid', gap: 6, marginTop: 8 }}>Why not? (optional)<input maxLength={500} value={text} onChange={(e) => setText(e.target.value)} /></label>
                  <div className="form-actions">
                    <button className="danger" disabled={busy}>Decline lead</button>
                    <button type="button" onClick={() => setDeclining(null)}>Cancel</button>
                  </div>
                </form>
              )}

              {l.status === 'accepted' && updating !== l.id && (
                <div className="form-actions"><button className="primary" onClick={() => { setUpdating(l.id); setText(''); }}>Post an update</button></div>
              )}
              {updating === l.id && (
                <form onSubmit={(e: FormEvent) => { e.preventDefault(); post(l.id, null); }}>
                  <label style={{ display: 'grid', gap: 6, marginTop: 8 }}>What’s happened?<textarea rows={3} maxLength={2000} value={text} onChange={(e) => setText(e.target.value)} placeholder="e.g. Called them, demo booked for Friday" /></label>
                  <div className="form-actions">
                    <button className="primary" disabled={busy || !text.trim()}>Send update</button>
                    <button type="button" disabled={busy} onClick={() => post(l.id, 'won')}>Mark won</button>
                    <button type="button" disabled={busy} onClick={() => post(l.id, 'lost')}>Mark lost</button>
                    <button type="button" onClick={() => setUpdating(null)}>Cancel</button>
                  </div>
                </form>
              )}

              {(l.updates || []).length > 0 && (
                <ul className={s.sub} style={{ margin: '8px 0 0', paddingLeft: 18 }}>
                  {l.updates.map((u: any, i: number) => (
                    <li key={i}>{formatDate(u.created_at)}: {u.body || LEAD_STATUS[u.status]?.[1] || (u.status === 'declined' ? 'Declined' : '')}</li>
                  ))}
                </ul>
              )}
            </div>
          );
        })}
      </div>
    </section>
  );
}
