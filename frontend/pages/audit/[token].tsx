import Head from 'next/head';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import Skeleton from '@/components/Skeleton';
import { getSupabase } from '@/lib/supabase';
import p from '@/styles/public.module.css';
import g from '@/styles/governance.module.css';

// Public, read only: an auditor opens this from the link the company made for them.
// It shows one audit's requests and what was sent for each. It must not touch sign-in or the company choice.

const TOKEN = /^[0-9a-f]{64}$/;
type Guest = {
  company: string; label: string; expires_on: string;
  audit: { title: string; kind: string; auditor: string; scope: string; status: string; period_start: string | null; period_end: string | null; starts_on: string | null; ends_on: string | null; lead: string | null };
  requests: {
    ref: number; title: string; details: string; due_on: string | null; status: string; owner: string | null; response: string | null; auditor_note: string;
    submitted_at: string | null; accepted_at: string | null;
    files: { title: string; url: string | null; file_name: string | null; size_bytes: number | null; sha256: string | null; note: string | null; collected_on: string | null; result: any }[];
  }[];
};

const STATUS: Record<string, [string, string]> = {
  open: ['Being prepared', 'pending'], submitted: ['Sent to you', 'new'], accepted: ['Accepted', 'paid'], returned: ['Sent back', 'failed']
};
const day = (v?: string | null) => (v ? new Date(v.length === 10 ? `${v}T00:00:00` : v).toLocaleDateString('en-US', { month: 'short', day: 'numeric', year: 'numeric' }) : '-');
const size = (n?: number | null) => (!n ? '' : n > 1048576 ? `${(n / 1048576).toFixed(1)} MB` : `${Math.max(1, Math.round(n / 1024))} KB`);

export default function AuditGuest() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [data, setData] = useState<Guest | null>(null);
  const [missing, setMissing] = useState('');

  useEffect(() => {
    if (!router.isReady) return;
    if (!TOKEN.test(token)) { setMissing('This link is not available.'); return; }
    getSupabase().rpc('grc_audit_guest', { p_token: token }).then(({ data: result, error }) => {
      if (error) setMissing('Something went wrong. Please try again.');
      else if (!result) setMissing('This link has expired or been turned off. Ask your contact for a new one.');
      else setData(result as Guest);
    });
  }, [router.isReady, token]);

  const done = data ? data.requests.filter((r) => r.status === 'accepted').length : 0;

  return (
    <div className={p.page}>
      <Head><title>{data ? `${data.audit.title} · ${data.company}` : 'Audit requests'}</title><meta name="robots" content="noindex" /></Head>
      <div className={p.wrap}>
        <div className={p.brand}>
          <div className={p.logo}>{(data?.company || 'A').charAt(0).toUpperCase()}</div>
          <div><div className={p.brandName}>{data?.company || 'Audit requests'}</div><div className={p.brandLine}>Read-only view for {data?.label || 'the auditor'}</div></div>
        </div>
        <div className={p.panel} style={{ padding: 28 }}>
          {missing ? <p className="muted">{missing}</p> : !data ? (
            <div style={{ display: 'grid', gap: 12 }}><Skeleton width="50%" height={24} /><Skeleton width="80%" /><Skeleton height={120} /></div>
          ) : (
            <div className="stack">
              <div>
                <h1 style={{ margin: 0, fontSize: 'var(--text-2xl)' }}>{data.audit.title}</h1>
                <p className="muted" style={{ margin: '4px 0 0' }}>
                  {data.audit.auditor ? `${data.audit.auditor}. ` : ''}{data.audit.period_start ? `Period ${day(data.audit.period_start)} to ${day(data.audit.period_end)}. ` : ''}
                  {data.audit.lead ? `Contact: ${data.audit.lead}. ` : ''}This link works until {day(data.expires_on)}.
                </p>
              </div>
              {data.audit.scope && <p className={g.text}>{data.audit.scope}</p>}
              <div className="stats">
                <div className="card"><span className="stat-label">Requests</span><span className="stat-value">{data.requests.length}</span></div>
                <div className="card"><span className="stat-label">Accepted</span><span className="stat-value">{done}</span></div>
                <div className="card"><span className="stat-label">Waiting for your review</span><span className="stat-value">{data.requests.filter((r) => r.status === 'submitted').length}</span></div>
              </div>
              <div className="table-wrap">
                <table>
                  <thead><tr><th>#</th><th>Request</th><th>Due</th><th>Status</th></tr></thead>
                  <tbody>
                    {data.requests.map((r) => (
                      <tr key={r.ref}>
                        <td className="num" style={{ verticalAlign: 'top' }}>{r.ref}</td>
                        <td className="wrap">
                          <strong>{r.title}</strong>
                          {r.details && <div className="muted small">{r.details}</div>}
                          {r.response && <p className="small" style={{ margin: '6px 0 0' }}>{r.response}</p>}
                          {r.files.length > 0 && (
                            <ul className="small" style={{ margin: '6px 0 0', paddingLeft: 18 }}>
                              {r.files.map((f, i) => (
                                <li key={i}>
                                  {f.url ? <a href={f.url} target="_blank" rel="noreferrer noopener">{f.title}</a> : <strong>{f.title}</strong>}
                                  {f.file_name && <span className="muted"> · {f.file_name}{f.size_bytes ? `, ${size(f.size_bytes)}` : ''}{f.sha256 ? `, SHA-256 ${f.sha256.slice(0, 12)}…` : ''}</span>}
                                  {f.collected_on && <span className="muted"> · collected {day(f.collected_on)}</span>}
                                  {f.note && <div className="muted">{f.note}</div>}
                                  {f.result?.summary && <div className="muted">{f.result.summary}</div>}
                                </li>
                              ))}
                            </ul>
                          )}
                          {r.files.some((f) => f.file_name && !f.url) && <div className="muted small">Ask {data.audit.lead || 'your contact'} for a copy of the files listed here.</div>}
                          {r.auditor_note && <div className="small" style={{ marginTop: 6 }}>Your note: {r.auditor_note}</div>}
                        </td>
                        <td style={{ verticalAlign: 'top' }}>{day(r.due_on)}</td>
                        <td style={{ verticalAlign: 'top' }}><span className={`badge ${STATUS[r.status][1]}`}>{STATUS[r.status][0]}</span></td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
              <p className="muted small" style={{ margin: 0 }}>This page is read only. To send feedback on a request, reply to your contact at {data.company}.</p>
            </div>
          )}
        </div>
      </div>
    </div>
  );
}
