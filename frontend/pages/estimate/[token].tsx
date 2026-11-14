import Head from 'next/head';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import { formatDate } from '@/lib/api';
import { getSupabase } from '@/lib/supabase';
import p from '@/styles/public.module.css';

// Public: the customer opens this from the estimate link, picks an option and signs. No sign-in.
const TOKEN = /^[0-9a-f]{64}$/;
const money = (value: any, currency: string) => {
  try {
    return Number(value || 0).toLocaleString(undefined, { style: 'currency', currency });
  } catch {
    return `${Number(value || 0).toFixed(2)} ${currency}`;
  }
};
const failure = (err: any) => (err?.code === 'P0001' ? err.message : 'Something went wrong. Please try again.');

export default function PublicEstimate() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [info, setInfo] = useState<any>(null);
  const [missing, setMissing] = useState('');
  const [chosen, setChosen] = useState('');
  const [name, setName] = useState('');
  const [agree, setAgree] = useState(false);
  const [declining, setDeclining] = useState(false);
  const [reason, setReason] = useState('');
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    if (!router.isReady) return;
    if (!TOKEN.test(token)) { setMissing('This estimate link is not available.'); return; }
    getSupabase().schema('field').rpc('estimate_by_token', { p_token: token }).then(({ data, error: err }) => {
      if (err) setMissing(failure(err));
      else if (!data) setMissing('This estimate link is not available.');
      else {
        setInfo(data);
        const options = (data as any).options || [];
        setChosen(options[Math.min(1, options.length - 1)]?.key || '');
      }
    });
  }, [router.isReady, token]);

  const call = async (fn: string, args: Record<string, unknown>) => {
    setBusy(true);
    setError('');
    const { data, error: err } = await getSupabase().schema('field').rpc(fn, { p_token: token, ...args });
    setBusy(false);
    if (err) setError(failure(err));
    else setInfo(data);
  };
  const approve = (event: FormEvent) => { event.preventDefault(); call('approve_estimate_by_token', { p_option: chosen, p_name: name }); };
  const decline = (event: FormEvent) => { event.preventDefault(); call('decline_estimate_by_token', { p_reason: reason }); };

  const options: any[] = info?.options || [];
  const picked = options.find((o) => o.key === (info?.chosen_option || chosen));
  const open = info?.status === 'sent' && !info?.expired;

  return (
    <div className={p.page}>
      <Head><title>{info ? `${info.label} from ${info.company}` : 'Your estimate'}</title><meta name="robots" content="noindex" /></Head>
      <div style={{ maxWidth: 960, margin: '0 auto', display: 'grid', gap: 16 }}>
        {missing ? (
          <div className={`${p.panel} ${p.message}`}>
            <div className="empty-state is-compact">
              <div className="empty-art" aria-hidden="true"><span className="empty-ring" /><Icon name="info" size={20} /></div>
              <h3>{missing}</h3>
              <p>Ask the company that sent it for a new link.</p>
            </div>
          </div>
        ) : !info ? (
          <div className={p.panel} style={{ display: 'grid', gap: 12 }}><Skeleton width="50%" height={24} /><Skeleton height={14} /><Skeleton height={160} radius={12} /></div>
        ) : (
          <>
            <div className={p.panel}>
              <p className="muted" style={{ margin: 0 }}>{info.company} · {info.label}</p>
              <h1 style={{ margin: '4px 0 6px', fontSize: 'var(--text-2xl)' }}>{info.title}</h1>
              <p className="muted" style={{ margin: 0 }}>
                For {info.customer_name}{info.site_address ? ` · ${info.site_address}` : ''}
                {info.valid_until ? ` · ${info.expired ? 'Expired' : 'Valid until'} ${formatDate(info.valid_until)}` : ''}
              </p>
              {info.notes && <p style={{ marginBottom: 0, whiteSpace: 'pre-wrap' }}>{info.notes}</p>}
            </div>

            {info.status === 'approved' && (
              <div className={`${p.panel} ${p.message}`}>
                <div className="empty-state is-compact tone-done">
                  <div className="empty-art" aria-hidden="true"><span className="empty-ring" /><Icon name="check" size={20} /></div>
                  <h3>Thank you, {info.signed_name}!</h3>
                  <p>You approved the {picked?.name} option ({money(picked?.total, info.currency)}). {info.company} will be in touch to book the visit.</p>
                </div>
              </div>
            )}
            {info.status === 'declined' && (
              <div className={`${p.panel} ${p.message}`}>
                <div className="empty-state is-compact"><h3>You declined this estimate</h3><p>Thanks for letting {info.company} know.</p></div>
              </div>
            )}

            <div role={open ? 'radiogroup' : undefined} aria-label="Options" style={{ display: 'grid', gap: 12, gridTemplateColumns: 'repeat(auto-fit, minmax(240px, 1fr))' }}>
              {options.map((o) => {
                const active = (info.chosen_option || chosen) === o.key;
                return (
                  <div key={o.key} className={p.panel} role={open ? 'radio' : undefined} aria-checked={open ? active : undefined} tabIndex={open ? 0 : undefined}
                    onClick={() => open && setChosen(o.key)} onKeyDown={(e) => { if (open && (e.key === ' ' || e.key === 'Enter')) { e.preventDefault(); setChosen(o.key); } }}
                    style={{ cursor: open ? 'pointer' : 'default', outline: active ? '2px solid var(--accent)' : undefined, display: 'grid', gap: 8, alignContent: 'start' }}>
                    <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, alignItems: 'baseline' }}>
                      <h2 style={{ margin: 0, fontSize: 'var(--text-lg)' }}>{o.name}</h2>
                      {active && <Icon name="check" size={18} />}
                    </div>
                    <strong style={{ fontSize: 'var(--text-2xl)' }}>{money(o.total, info.currency)}</strong>
                    {o.description && <p className="muted" style={{ margin: 0 }}>{o.description}</p>}
                    <ul style={{ margin: 0, paddingLeft: 18, display: 'grid', gap: 4 }}>
                      {o.lines.map((l: any, i: number) => (
                        <li key={i}>{Number(l.quantity) !== 1 ? `${l.quantity} × ` : ''}{l.description} <span className="muted">· {money(l.amount, info.currency)}</span></li>
                      ))}
                    </ul>
                  </div>
                );
              })}
            </div>

            {info.status === 'sent' && info.expired && (
              <div className={p.panel}><p style={{ margin: 0 }}>This estimate has expired. Please ask {info.company} for a new one.</p></div>
            )}

            {open && !declining && (
              <form className={p.panel} onSubmit={approve} style={{ display: 'grid', gap: 12 }}>
                <h2 style={{ margin: 0, fontSize: 'var(--text-lg)' }}>Approve the {picked?.name} option</h2>
                <label>Type your full name to sign<input required minLength={2} maxLength={200} value={name} onChange={(e) => setName(e.target.value)} autoComplete="name" /></label>
                <label style={{ display: 'flex', gap: 8, alignItems: 'flex-start' }}>
                  <input type="checkbox" checked={agree} onChange={(e) => setAgree(e.target.checked)} style={{ width: 'auto', marginTop: 3 }} />
                  <span>I approve this work for {money(picked?.total, info.currency)} and agree that typing my name counts as my signature.</span>
                </label>
                {error && <p className="error" style={{ margin: 0 }}>{error}</p>}
                <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
                  <button className="primary" disabled={busy || !agree || name.trim().length < 2 || !picked} style={{ minHeight: 44 }}>Approve and sign</button>
                  <button type="button" className="ghost" onClick={() => setDeclining(true)}>No thanks</button>
                </div>
              </form>
            )}
            {open && declining && (
              <form className={p.panel} onSubmit={decline} style={{ display: 'grid', gap: 12 }}>
                <h2 style={{ margin: 0, fontSize: 'var(--text-lg)' }}>Decline this estimate?</h2>
                <label>Anything you’d like {info.company} to know? (optional)<textarea rows={3} maxLength={500} value={reason} onChange={(e) => setReason(e.target.value)} /></label>
                {error && <p className="error" style={{ margin: 0 }}>{error}</p>}
                <div style={{ display: 'flex', gap: 8 }}>
                  <button className="danger" disabled={busy}>Decline</button>
                  <button type="button" className="ghost" onClick={() => setDeclining(false)}>Back</button>
                </div>
              </form>
            )}
          </>
        )}
      </div>
    </div>
  );
}
