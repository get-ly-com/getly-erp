import EmptyState from '@/components/EmptyState';
import { useCallback, useEffect, useState } from 'react';
import { AiStopReminder } from '@/components/admin/AiStop';
import PlatformAskModal from '@/components/admin/PlatformAskModal';
import { PlatformPage } from '@/components/admin/PlatformGate';
import PlatformSupportRequests from '@/components/admin/PlatformSupportRequests';
import useTab from '@/components/admin/useTab';
import PlatformHelpAdmin from '@/components/PlatformHelpAdmin';
import PlatformStatusAdmin from '@/components/PlatformStatusAdmin';
import PlatformGuardAdmin from '@/components/PlatformGuardAdmin';
import PlatformTempAccess from '@/components/PlatformTempAccess';
import PlatformUpgrades from '@/components/PlatformUpgrades';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { reasonProblems } from '@/lib/aiStop';
import { formatDate } from '@/lib/api';
import { getSupabase } from '@/lib/supabase';
import { PlatformUser, platformApi } from '@/lib/platform';
import { SUPPORT_MINUTES, supportProblems } from '@/lib/platformAdmin';
import useSubmit from '@/lib/useSubmit';
import a from '@/styles/access.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Platform admin panel: every user and every company on ErpJoy, for the platform's own staff.
// Reached by URL (/dashboard/platform). Anyone not on the platform admin list sees nothing.
export default function Platform() {
  return (
    <PlatformPage title="Platform admin" line="Every user and company on ErpJoy. Every action here is recorded in the audit log.">
      <PlatformApp />
    </PlatformPage>
  );
}

const TABS = [['overview', 'Overview'], ['users', 'Users'], ['companies', 'Companies'], ['upgrades', 'Upgrades'], ['temporary', 'Temporary access'], ['admins', 'Platform admins'], ['help', 'Help articles'], ['status', 'Status page'], ['guard', 'Guard'], ['audit', 'Audit log']] as const;
type Tab = typeof TABS[number][0];
const TAB_KEYS = TABS.map(([key]) => key);

function PlatformApp() {
  const [tab, setTab] = useTab<Tab>(TAB_KEYS);

  return (
    <div className="stack">
      <div className="tabs" role="tablist">
        {TABS.map(([key, label]) => (
          <button key={key} role="tab" aria-selected={tab === key} className={tab === key ? 'active' : ''} onClick={() => setTab(key)}>{label}</button>
        ))}
      </div>
      {tab === 'overview' && <OverviewTab />}
      {tab === 'users' && <UsersTab />}
      {tab === 'companies' && <CompaniesTab />}
      {tab === 'upgrades' && <PlatformUpgrades />}
      {tab === 'temporary' && <PlatformTempAccess />}
      {tab === 'admins' && <AdminsTab />}
      {tab === 'help' && <PlatformHelpAdmin />}
      {tab === 'status' && <PlatformStatusAdmin />}
      {tab === 'guard' && <PlatformGuardAdmin />}
      {tab === 'audit' && <AuditTab />}
    </div>
  );
}

// One action at a time; reload after each so the screen always shows the database
function useAct(reload: () => Promise<unknown>) {
  const { busy, run: once } = useSubmit();
  const act = (action: () => Promise<unknown>, done: string) => once(async () => {
    try {
      await action();
      toast.success(done);
      await reload();
    } catch (err: any) {
      toast.error(err.message);
    }
  });
  return { busy, act };
}

// ------------------------------------------------------------------ Overview
function OverviewTab() {
  const [d, setD] = useState<any>(null);
  useEffect(() => { platformApi.overview().then(setD).catch((err) => toast.error(err.message)); }, []);
  const [t, setT] = useState<any[] | null>(null);
  useEffect(() => { platformApi.traction().then((r: any) => setT(r || [])).catch(() => setT([])); }, []);
  if (!d) return <Skeleton width="100%" height={140} />;
  const max = Math.max(1, ...d.signups.map((s: any) => s.n));
  return (
    <div className="stack">
      <AiStopReminder />
      <div className={a.kpis}>
        <div className={a.kpi}><strong>{d.users}</strong><span>Users</span></div>
        <div className={a.kpi}><strong>{d.users_7d}</strong><span>New in 7 days</span></div>
        <div className={a.kpi}><strong>{d.active_30d}</strong><span>Signed in, last 30 days</span></div>
        <div className={a.kpi}><strong>{d.companies_active}</strong><span>Active companies</span></div>
        <div className={a.kpi}><strong className={d.companies_suspended ? a.no : ''}>{d.companies_suspended}</strong><span>Suspended companies</span></div>
        <div className={a.kpi}><strong className={d.suspended_users ? a.no : ''}>{d.suspended_users}</strong><span>Suspended users</span></div>
        <div className={a.kpi}><strong>{d.with_two_step}</strong><span>Using two-step sign-in</span></div>
        <div className={a.kpi}><strong>{d.unconfirmed}</strong><span>Email not confirmed</span></div>
      </div>
      {t && t.length > 0 && (
        <div className="card">
          <div className={a.section}>
            <h2>Traction, week by week</h2>
            <p className="muted small" style={{ margin: 0 }}>The only numbers that matter during the freeze. Platform admins and demo companies are left out.</p>
            <div className="table-wrap"><table className="table">
              <thead><tr><th>Week of</th><th className="num">Waitlist</th><th className="num">Sign-ups</th><th className="num">Companies using it</th><th className="num">Invoices</th></tr></thead>
              <tbody>
                {[...t].reverse().map((w) => (
                  <tr key={w.week}><td>{formatDate(w.week)}</td><td className="num">{w.waitlist}</td><td className="num">{w.signups}</td><td className="num">{w.active_companies}</td><td className="num">{w.invoices}</td></tr>
                ))}
              </tbody>
            </table></div>
          </div>
        </div>
      )}
      <div className="card">
        <div className={a.section}>
          <h2>Sign-ups, last 30 days</h2>
          <div style={{ display: 'flex', alignItems: 'end', gap: 3, height: 90 }} role="img" aria-label="Sign-ups per day">
            {d.signups.map((s: any) => (
              <div key={s.day} title={`${s.day}: ${s.n}`} style={{ flex: 1, height: `${Math.max(4, (s.n / max) * 100)}%`, background: s.n ? 'var(--accent)' : 'var(--border)', borderRadius: 2 }} />
            ))}
          </div>
        </div>
      </div>
      <DemoSignIns />
    </div>
  );
}

// Try every role in the QA test company. Staff sign in with the passwords kept in demo-logins.local.md;
// customers and suppliers have no passwords, so a fresh one-time link opens their portal in a new tab.
function DemoSignIns() {
  const open = async (kind: 'customer' | 'supplier') => {
    const tab = window.open('about:blank', '_blank');
    try {
      const path = await platformApi.demoPortalLink(kind);
      if (tab) tab.location.href = path; else window.location.href = path;
    } catch (err: any) {
      tab?.close();
      toast.error(err.message);
    }
  };
  return (
    <div className="card">
      <h3 style={{ marginTop: 0 }}>Demo sign-ins</h3>
      <p className="muted small">All inside “AI QA Tenant (TEST DATA)”. Staff passwords are in demo-logins.local.md on the build machine. Sign in to staff accounts in a private window so this session stays open.</p>
      <ul className="small" style={{ margin: '8px 0 12px', paddingLeft: 18 }}>
        <li><strong>demo-admin@get-ly.test</strong>: company admin</li>
        <li><strong>demo-accountant@get-ly.test</strong>: accountant</li>
        <li><strong>demo-employee@get-ly.test</strong>: employee on the Customer desk role</li>
      </ul>
      <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
        <button className="small" onClick={() => open('customer')}>Open customer portal</button>
        <button className="small" onClick={() => open('supplier')}>Open supplier portal</button>
      </div>
    </div>
  );
}

// ------------------------------------------------------------------ Users
function UsersTab() {
  const [query, setQuery] = useState('');
  const [data, setData] = useState<{ total: number; rows: PlatformUser[] } | null>(null);
  const [page, setPage] = useState(0);
  const [suspending, setSuspending] = useState<PlatformUser | null>(null);
  const SIZE = 25;
  const load = useCallback(() => platformApi.users(query, SIZE, page * SIZE).then(setData).catch((err) => toast.error(err.message)), [query, page]);
  useEffect(() => { load(); }, [load]);
  const { busy, act } = useAct(load);

  // ErpJoy staff never see or choose someone's password: the person gets the normal reset email
  const sendReset = async (u: PlatformUser) => {
    if (!(await confirmDialog(`Send a password reset email to ${u.email}? They choose the new password themselves.`, { confirmLabel: 'Send email' }))) return;
    act(async () => {
      const { error } = await getSupabase().auth.resetPasswordForEmail(u.email, { redirectTo: `${window.location.origin}/reset-password` });
      if (error) throw error;
      await platformApi.noteReset(u.id);
    }, `Reset email sent to ${u.email}`);
  };

  return (
    <div className="card">
      <div className={a.row}>
        <label>Search by email<input type="search" value={query} onChange={(e) => { setQuery(e.target.value); setPage(0); }} placeholder="name@company.com" /></label>
        <span className="muted">{data ? `${data.total} users` : ''}</span>
      </div>

      {suspending && (
        <PlatformAskModal danger title={`Suspend ${suspending.email}?`} line="They are signed out and cannot sign in."
          fields={[{ key: 'reason', label: 'Reason' }]} confirm="Suspend user"
          onSubmit={async (v) => { await platformApi.suspendUser(suspending.id, true, v.reason); setSuspending(null); toast.success('User suspended'); await load(); }}
          onClose={() => setSuspending(null)} />
      )}

      {!data ? <Skeleton width="100%" height={160} /> : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>User</th><th>Companies</th><th>Joined</th><th>Last sign-in</th><th>Status</th><th /></tr></thead>
            <tbody>
              {data.rows.length === 0 && <tr><td colSpan={6} className="muted">No users match.</td></tr>}
              {data.rows.map((u) => (
                <tr key={u.id}>
                  <td>
                    <strong>{u.email}</strong>
                    <div className={a.pills}>
                      {u.platform_admin && <span className="badge info">platform admin</span>}
                      {u.two_step && <span className="badge approved">two-step</span>}
                      {!u.confirmed && <span className="badge pending">email unconfirmed</span>}
                    </div>
                  </td>
                  <td>{u.companies.length === 0 ? <span className="muted">none</span> : u.companies.map((c) => (
                    <div key={c.tenant_id}>{c.name} <span className="muted">· {c.role}{c.active ? '' : ' · suspended'}</span></div>
                  ))}
                    {u.owned !== undefined && <div className="muted small">Owns {u.owned} of {u.company_limit == null ? 'no limit' : u.company_limit}</div>}</td>
                  <td>{formatDate(u.created_at)}</td>
                  <td>{u.last_sign_in_at ? formatDate(u.last_sign_in_at) : <span className="muted">never</span>}</td>
                  <td><span className={`badge ${u.suspended ? 'rejected' : 'approved'}`}>{u.suspended ? 'suspended' : 'active'}</span></td>
                  <td>
                    {!u.platform_admin && (
                      <span className="row-actions">
                        <button className="small ghost" disabled={busy} onClick={() => sendReset(u)}>Send password reset</button>
                        <button className="small ghost" disabled={busy} onClick={() => act(() => platformApi.signOutUser(u.id), 'Signed out everywhere')}>Sign out</button>
                        <button className="small ghost" disabled={busy}
                          onClick={() => {
                            const v = window.prompt(`How many companies may ${u.email} own? Now ${u.company_limit ?? 'no limit'}. Leave empty for the default (100).`, String(u.company_limit ?? ''));
                            if (v === null) return;
                            const n = v.trim() === '' ? null : Number(v);
                            if (n !== null && (!Number.isInteger(n) || n < 1 || n > 10000)) { toast.error('Enter a whole number from 1 to 10,000'); return; }
                            act(() => platformApi.setCompanyLimit(u.id, n), 'Company limit saved');
                          }}>Company limit</button>
                        {u.suspended ? (
                          <button className="small ghost" disabled={busy} onClick={() => act(() => platformApi.suspendUser(u.id, false), 'User reinstated')}>Reinstate</button>
                        ) : (
                          <button className="small ghost danger" disabled={busy}
                            onClick={() => setSuspending(u)}>Suspend</button>
                        )}
                      </span>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {data && data.total > SIZE && (
        <div className={a.row}>
          <button className="ghost" disabled={page === 0} onClick={() => setPage(page - 1)}>Previous</button>
          <span className="muted">Page {page + 1} of {Math.ceil(data.total / SIZE)}</span>
          <button className="ghost" disabled={(page + 1) * SIZE >= data.total} onClick={() => setPage(page + 1)}>Next</button>
        </div>
      )}
    </div>
  );
}

// ------------------------------------------------------------------ Companies
function CompaniesTab() {
  const [query, setQuery] = useState('');
  const [rows, setRows] = useState<any[] | null>(null);
  const load = useCallback(() => platformApi.companies(query).then(setRows).catch((err) => toast.error(err.message)), [query]);
  useEffect(() => { load(); }, [load]);
  const { busy, act } = useAct(load);
  const [asking, setAsking] = useState<any>(null);
  const [suspending, setSuspending] = useState<any>(null);
  const [asked, setAsked] = useState(0);   // reloads the request list after a new one
  const sendRequest = async (c: any, reason: string, minutes: number) => {
    await platformApi.supportRequest(c.id, reason, minutes);
    setAsking(null);
    setAsked((n) => n + 1);
    toast.success(`Request sent to ${c.name}`);
  };

  return (
    <div className="card">
      <PlatformSupportRequests version={asked} />
      {asking && (
        <PlatformAskModal
          title={`Ask to look inside ${asking.name}`}
          line="The company’s owners and admins get this request on their Access page. You can look only after one of them approves, and you cannot change anything."
          fields={[
            { key: 'reason', label: 'Why do you need to look?', required: true, help: 'The company reads this.' },
            { key: 'minutes', label: 'For how many minutes?', type: 'number', initial: String(SUPPORT_MINUTES.usual), min: SUPPORT_MINUTES.min, max: SUPPORT_MINUTES.max, required: true }
          ]}
          validate={(v) => supportProblems({ reason: v.reason, minutes: v.minutes })}
          confirm="Send request" onSubmit={(v) => sendRequest(asking, v.reason.trim(), Number(v.minutes))} onClose={() => setAsking(null)}
        />
      )}
      {suspending && (
        <PlatformAskModal danger title={`Suspend ${suspending.name}?`} line="It becomes read-only at once: its people can view and export, but not change anything. Its API keys and automations stop too. The company is not told automatically, so tell its owner yourself."
          fields={[{ key: 'reason', label: 'Reason', required: true, help: 'Kept in the history.' }]} validate={(v) => reasonProblems(v.reason, true)} confirm="Suspend company"
          onSubmit={async (v) => { await platformApi.setCompanyActive(suspending.id, false, v.reason); setSuspending(null); toast.success('Company suspended'); await load(); }}
          onClose={() => setSuspending(null)} />
      )}
      <div className={a.row}><label>Search by company name<input type="search" value={query} onChange={(e) => setQuery(e.target.value)} /></label></div>
      {!rows ? <Skeleton width="100%" height={140} /> : rows.length === 0 ? <EmptyState compact icon="search" title={query ? `No companies match “${query}”` : 'No companies yet'} line={query ? 'Check the spelling or search part of the name.' : 'Companies appear here as people sign up.'} action={query ? { label: 'Clear search', onClick: () => setQuery('') } : undefined} /> : rows.map((c) => (
        <div key={c.id} className={a.section}>
          <h2>{c.name} <span className={`badge ${c.active ? 'approved' : 'rejected'}`}>{c.active ? 'active' : 'suspended'}</span>
            <span className="muted"> · {c.members} {c.members === 1 ? 'person' : 'people'} · since {formatDate(c.created_at)}</span></h2>
          {c.people.map((p: any) => (
            <div key={p.user_id} className={a.rule}>
              <strong>{p.email}</strong>{p.suspended && <span className="badge rejected">suspended</span>}
              <select aria-label={`Role for ${p.email}`} value={p.role} disabled={busy}
                onChange={(e) => act(() => platformApi.setMemberRole(c.id, p.user_id, e.target.value), 'Role changed')}>
                {['owner', 'admin', 'accountant', 'viewer'].map((r) => <option key={r}>{r}</option>)}
              </select>
              <button className="small ghost danger" disabled={busy}
                onClick={async () => (await confirmDialog(`Remove ${p.email} from ${c.name}?`)) && act(() => platformApi.removeMember(c.id, p.user_id), 'Removed')}>Remove</button>
            </div>
          ))}
          <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
            <button className="ghost" disabled={busy} onClick={() => setAsking(c)}>Ask to look inside</button>
            {c.active ? (
              <button className="ghost danger" disabled={busy}
                onClick={() => setSuspending(c)}>Suspend company</button>
            ) : (
              <button className="primary" disabled={busy} onClick={() => act(() => platformApi.setCompanyActive(c.id, true), 'Company reactivated. A trial or overdue payment carries on as before.')}>Reactivate company</button>
            )}
          </div>
        </div>
      ))}
    </div>
  );
}

// ------------------------------------------------------------------ Platform admins
function AdminsTab() {
  const [rows, setRows] = useState<any[] | null>(null);
  const [email, setEmail] = useState('');
  const load = useCallback(() => platformApi.admins().then(setRows).catch((err) => toast.error(err.message)), []);
  useEffect(() => { load(); }, [load]);
  const { busy, act } = useAct(load);
  if (!rows) return <Skeleton width="100%" height={100} />;
  return (
    <div className="card">
      <div className={a.section}>
        <h2>Platform admins</h2>
        <p className="muted">These accounts can open this panel. They sign in with their normal ErpJoy email and password.</p>
        {rows.map((r) => (
          <div key={r.user_id} className={a.rule}>
            <strong>{r.email}</strong>{r.me && <span className="muted">(you)</span>}<span className="muted">since {formatDate(r.added_at)}</span>
            {!r.me && <button className="small ghost danger" disabled={busy}
              onClick={async () => (await confirmDialog(`Remove ${r.email} as a platform admin?`)) && act(() => platformApi.removeAdmin(r.user_id), 'Removed')}>Remove</button>}
          </div>
        ))}
        <form className={a.row} onSubmit={(e) => { e.preventDefault(); act(async () => { await platformApi.addAdmin(email); setEmail(''); }, 'Platform admin added'); }}>
          <label>Add by email (they must already have an account)<input type="email" required value={email} onChange={(e) => setEmail(e.target.value)} /></label>
          <button className="primary" disabled={busy}>Add</button>
        </form>
      </div>
    </div>
  );
}

// ------------------------------------------------------------------ Audit
function AuditTab() {
  const [rows, setRows] = useState<any[] | null>(null);
  useEffect(() => { platformApi.audit().then(setRows).catch((err) => toast.error(err.message)); }, []);
  if (!rows) return <Skeleton width="100%" height={140} />;
  return (
    <div className="card">
      <p className="muted">The last 200 actions by platform admins.</p>
      <div className="table-wrap">
        <table>
          <thead><tr><th>When</th><th>Admin</th><th>Action</th><th>User</th><th>Company</th><th>Detail</th></tr></thead>
          <tbody>
            {rows.length === 0 && <tr><td colSpan={6} className="muted">Nothing yet.</td></tr>}
            {rows.map((r, i) => (
              <tr key={i}>
                <td>{new Date(r.at).toLocaleString()}</td><td>{r.admin}</td><td>{String(r.action).replace(/_/g, ' ')}</td>
                <td>{r.user || ''}</td><td>{r.company || ''}</td>
                <td className="muted">{Object.entries(r.detail || {}).filter(([, v]) => v).map(([k, v]) => `${k}: ${v}`).join(', ')}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </div>
  );
}
