import { FormEvent, useCallback, useEffect, useState } from 'react';
import { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';

// The shop's web addresses: the free get-ly.com/store/<name> link, and the company's own domain (migration 1505).
// Connecting a domain: save it, add one DNS record at the domain registrar, then Check.
const STATUS: Record<string, [string, string]> = {
  live: ['paid', 'Live'],
  pending: ['pending', 'Waiting for DNS'],
  problem: ['due', 'Needs a fix']
};

export default function ShopDomain() {
  const account = useAccount();
  const canEdit = !!account?.isManager;
  const [data, setData] = useState<any>(null);
  const [domain, setDomain] = useState('');
  const [check, setCheck] = useState<any>(null);
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const d = await rpc('commerce', 'get_shop_domain');
      setData(d);
      setDomain(d?.domain || '');
    } catch (err: any) {
      setProblem(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const verify = () => run(async () => {
    setProblem('');
    try {
      const { data: session } = await getSupabase().auth.getSession();
      const res = await fetch('/api/shop/domain', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${session.session?.access_token || ''}` },
        body: JSON.stringify({ tenant: account?.tenantId })
      });
      const body = await res.json();
      if (!res.ok) throw new Error(body.error || 'The check didn’t run');
      setCheck(body);
      setData(await rpc('commerce', 'set_shop_domain_check', { p_status: body.status, p_detail: body.detail }));
      if (body.status === 'live') toast.success('Your domain is live', { detail: domain });
    } catch (err: any) {
      setProblem(err.message);
    }
  });

  const save = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      setProblem('');
      try {
        const d = await rpc('commerce', 'save_shop_domain', { p_domain: domain });
        setData(d);
        setDomain(d?.domain || '');
        setCheck(null);
        toast.success(d?.domain ? 'Domain saved' : 'Domain removed', { detail: d?.domain ? 'Add the DNS record below, then check it' : undefined });
      } catch (err: any) {
        setProblem(err.message);
      }
    });
  };

  if (!data) return problem ? <ErrorNotice message={problem} /> : null;
  const free = data.slug ? `get-ly.com/store/${data.slug}` : '';
  const apex = (data.domain || '').split('.').length === 2;
  const [tone, label] = STATUS[data.status] || ['', ''];
  const copy = (text: string) => navigator.clipboard?.writeText(text).then(() => toast.success('Copied'));

  return (
    <section className="card" aria-labelledby="dom-h">
      <h3 id="dom-h" className={s.title}>Web address</h3>
      <div className="stack" style={{ gap: 12 }}>
        {free && (
          <div className={s.linkBox}>
            <span className="small" style={{ minWidth: 120 }}>Free address</span>
            <code>https://{free}</code>
            <button type="button" className="small always" onClick={() => copy(`https://${free}`)}>Copy</button>
            <a className="button small" href={`https://${free}`} target="_blank" rel="noreferrer">Open</a>
          </div>
        )}
        <form onSubmit={save} className="stack" style={{ gap: 8 }}>
          <label>Your own domain
            <span className={s.codeRow}>
              <input value={domain} onChange={(e) => setDomain(e.target.value.trim().toLowerCase())} placeholder="shop.yourbrand.com" disabled={!canEdit} spellCheck={false} />
              {canEdit && <button className="primary" disabled={busy || domain === (data.domain || '')}>{!domain && data.domain ? 'Remove' : 'Save'}</button>}
            </span>
            <span className="muted small">A domain you own. A subdomain like shop.yourbrand.com is easiest. Leave empty and save to stop using one.</span>
          </label>
        </form>
        {data.domain && (
          <div className="stack" style={{ gap: 8 }}>
            <div className={s.nextStep} style={{ margin: 0 }}>
              <span><strong>{data.domain}</strong> {label && <span className={`badge ${tone}`}>{label}</span>}{data.detail && <span className="muted"> · {data.detail}</span>}</span>
              {canEdit && <button type="button" className="small always" disabled={busy} onClick={verify}>{busy ? 'Checking…' : 'Check now'}</button>}
            </div>
            {data.status !== 'live' && (
              <>
                <p className="small" style={{ margin: 0 }}>At the company where you bought the domain, add this record:</p>
                <div className="table-wrap">
                  <table>
                    <thead><tr><th>Type</th><th>Name</th><th>Value</th><th /></tr></thead>
                    <tbody>
                      <tr>
                        <td>{apex ? 'A' : 'CNAME'}</td>
                        <td><code>{apex ? '@' : data.domain.split('.')[0]}</code></td>
                        <td><code>{apex ? '76.76.21.21' : 'cname.vercel-dns.com'}</code></td>
                        <td className="row-actions"><button type="button" className="small always" onClick={() => copy(apex ? '76.76.21.21' : 'cname.vercel-dns.com')}>Copy</button></td>
                      </tr>
                    </tbody>
                  </table>
                </div>
                <p className="muted small" style={{ margin: 0 }}>DNS changes can take up to an hour. HTTPS is switched on for you once the record is found. Your free address keeps working.</p>
              </>
            )}
            {check && check.status !== 'live' && (check.cname.length > 0 || check.a.length > 0) && <p className="muted small" style={{ margin: 0 }}>Found now: {[...check.cname, ...check.a].join(', ')}</p>}
          </div>
        )}
        <ErrorNotice message={problem} />
      </div>
    </section>
  );
}
