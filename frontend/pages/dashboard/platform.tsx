import EmptyState from '@/components/EmptyState';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import PlatformHelpAdmin from '@/components/PlatformHelpAdmin';
import PlatformStatusAdmin from '@/components/PlatformStatusAdmin';
import PlatformGuardAdmin from '@/components/PlatformGuardAdmin';
import PlatformTempAccess from '@/components/PlatformTempAccess';
import PlatformUpgrades from '@/components/PlatformUpgrades';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, rememberCompany } from '@/lib/api';
import { getSupabase } from '@/lib/supabase';
import { PlatformUser, platformApi, randomPassword } from '@/lib/platform';
import { isLeakedPassword, LEAKED_PASSWORD_MESSAGE } from '@/lib/leakedPassword';
import useSubmit from '@/lib/useSubmit';
import a from '@/styles/access.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Platform admin panel: every user and every company on ErpJoy, for the platform's own staff.
// Reached by URL (/dashboard/platform). Anyone not on the platform admin list sees nothing.
export default function Platform() {
  return <AppShell><PlatformApp /></AppShell>;
}

const TABS = [['overview', 'Overview'], ['users', 'Users'], ['companies', 'Companies'], ['upgrades', 'Upgrades'], ['temporary', 'Temporary access'], ['admins', 'Platform admins'], ['help', 'Help articles'], ['status', 'Status page'], ['guard', 'Guard'], ['audit', 'Audit log']] as const;
type Tab = typeof TABS[number][0];

function PlatformApp() {
  const [allowed, setAllowed] = useState<boolean | null>(null);
  const [tab, setTab] = useState<Tab>('overview');
  useEffect(() => {
    (async () => {
      const ok = Boolean(await platformApi.isAdmin());
      if (ok) {
        // Admin actions need a two-factor sign-in (the database refuses them otherwise): set it up or enter the code first
        const { data: level } = await getSupabase().auth.mfa.getAuthenticatorAssuranceLevel();
        if (level?.currentLevel !== 'aal2') { window.location.replace('/mfa?next=%2Fsaas%2Fplatform&reason=required'); return; }
      }
      setAllowed(ok);
    })().catch(() => setAllowed(false));
  }, []);

  if (allowed === null) return <div className="stack" role="status" aria-label="Loading"><Skeleton width={220} height={28} /><Skeleton width="100%" height={160} /></div>;
  if (!allowed) return <div className="stack"><h1>Not available</h1><p className="muted">This page is for the platform&apos;s own admins.</p></div>;

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Platform admin</h1>
          <p className="muted">Every user and company on ErpJoy. Every action here is recorded in the audit log.</p>
        </div>
      </div>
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
  const [pw, setPw] = useState<{ user: PlatformUser; password: string; confirm: string } | null>(null);
  const SIZE = 25;
  const load = useCallback(() => platformApi.users(query, SIZE, page * SIZE).then(setData).catch((err) => toast.error(err.message)), [query, page]);
  useEffect(() => { load(); }, [load]);
  const { busy, act } = useAct(load);

  const submitPassword = (event: FormEvent) => {
    event.preventDefault();
    if (!pw) return;
    act(async () => {
      if (await isLeakedPassword(pw.password)) throw new Error(LEAKED_PASSWORD_MESSAGE);
      await platformApi.setPassword(pw.user.id, pw.password); setPw(null); }, 'Password set. They are signed out everywhere.');
  };

  return (
    <div className="card">
      <div className={a.row}>
        <label>Search by email<input type="search" value={query} onChange={(e) => { setQuery(e.target.value); setPage(0); }} placeholder="name@company.com" /></label>
        <span className="muted">{data ? `${data.total} users` : ''}</span>
      </div>

      {pw && (
        <form onSubmit={submitPassword} className={a.section}>
          <h2>Set a password for {pw.user.email}</h2>
          <p className="muted">
            Use this when someone is locked out. They are signed out everywhere and should change it after signing in. Share it in person or by phone,
            not by email or chat. It is never saved in the audit log.
          </p>
          <div className={a.row}>
            <label>New password (10+ characters, letters and numbers)
              <input required autoComplete="new-password" value={pw.password} onChange={(e) => setPw({ ...pw, password: e.target.value })} />
            </label>
            <button type="button" className="ghost" onClick={() => setPw({ ...pw, password: randomPassword() })}>Generate one</button>
          </div>
          <div className={a.row}>
            <label>Type their email to confirm<input required value={pw.confirm} onChange={(e) => setPw({ ...pw, confirm: e.target.value })} placeholder={pw.user.email} /></label>
            <button className="primary" disabled={busy || pw.confirm.trim().toLowerCase() !== pw.user.email.toLowerCase() || pw.password.length < 10}>Set password</button>
            <button type="button" className="ghost" onClick={() => setPw(null)}>Cancel</button>
          </div>
        </form>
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
                        <button className="small ghost" disabled={busy} onClick={() => setPw({ user: u, password: '', confirm: '' })}>Set password</button>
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
                            onClick={() => { const reason = window.prompt(`Suspend ${u.email}? They are signed out and cannot sign in. Reason (optional):`); if (reason !== null) act(() => platformApi.suspendUser(u.id, true, reason), 'User suspended'); }}>Suspend</button>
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
  // Read-only support view: you become a Viewer in this company for a while, with every change blocked
  const lookInside = async (c: any) => {
    const reason = window.prompt(`Look inside ${c.name}, read-only. Why? (they see this in their access log)`);
    if (!reason) return;
    const minutes = Number(window.prompt('For how many minutes? (5 to 60)', '30'));
    if (!minutes) return;
    try {
      await platformApi.supportStart(c.id, reason, minutes);
      rememberCompany(c.id);
      window.location.href = '/dashboard/today';
    } catch (err: any) { toast.error(err.message); }
  };

  return (
    <div className="card">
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
            <button className="ghost" disabled={busy} onClick={() => lookInside(c)}>Look inside (read-only)</button>
            {c.active ? (
              <button className="ghost danger" disabled={busy}
                onClick={() => { const reason = window.prompt(`Suspend ${c.name}? Its API keys and automations stop. Reason (optional):`); if (reason !== null) act(() => platformApi.setCompanyActive(c.id, false, reason), 'Company suspended'); }}>Suspend company</button>
            ) : (
              <button className="primary" disabled={busy} onClick={() => act(() => platformApi.setCompanyActive(c.id, true), 'Company reactivated')}>Reactivate company</button>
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
