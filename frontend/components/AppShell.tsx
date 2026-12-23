import Link from 'next/link';
import ModuleTemplates from '@/components/ModuleTemplates';
import { useRouter } from 'next/router';
import { ReactNode, createContext, useCallback, useContext, useEffect, useLayoutEffect, useRef, useState } from 'react';
import { celebrate } from '@/components/Celebrate';
import { BrandLockup } from '@/components/BrandMark';
import CommandPalette, { openPalette, rememberRecent } from '@/components/CommandPalette';
import ExplainButton from '@/components/ExplainPanel';
import HelpDrawer from '@/components/HelpDrawer';
import Icon from '@/components/Icon';
import InstallAppButton from '@/components/InstallAppButton';
import NotificationBell from '@/components/NotificationBell';
import { ShortcutsSheet, useShortcuts } from '@/components/Shortcuts';
import Skeleton, { SkeletonPage } from '@/components/Skeleton';
import WordsPreviewBar from '@/components/words/PreviewBar';
import { openCompany, rememberCompany, savedCompanyId } from '@/lib/api';
import { boot } from '@/lib/boot';
import { useFocusModules } from '@/lib/companyProfile';
import { industryCatalog, useIndustry, wordsOf, type CatalogIndustry, type Words } from '@/lib/industry';
import { industryPack } from '@/lib/packs';
import { explainModuleFor } from '@/lib/explain';
import { isAppPage, useCompanyLinks } from '@/lib/companyLinks';
import { canSee, useAllowedModules } from '@/lib/navAccess';
import { fitsIndustry, isProductOn, isProductPlanLocked, useModuleState } from '@/lib/installedModules';
import ModuleGate from '@/components/ModuleOff';
import GuestShell from '@/components/GuestShell';
import StaffShell from '@/components/admin/StaffShell';
import { guestSession } from '@/lib/tempAccess';
import { TrialBanner } from '@/components/LockedModule';
import SendingBanner from '@/components/SendingBanner';
import { ALL_PRODUCTS, NAV_ADMIN, NAV_FOOT, NAV_GROUPS, NavProduct, PAGE_INDEX, groupFor, productFor, sectionFor } from '@/lib/nav';
import { finishSetup, useSetup } from '@/lib/setup';
import { getSupabase } from '@/lib/supabase';
import { ThemePref, getThemePref, onThemeChange, resolveTheme, setThemePref } from '@/lib/theme';
import { isMac, store, useDismiss } from '@/lib/ui';
import { ownWords, refreshWords, w, type LiveWords } from '@/lib/words/live';
import { rpc } from '@/lib/db';

type Company = { id: string; name: string; role: string };
type Me = { user: { id?: string; email: string; guest?: boolean }; tenant: Company; tenants: Company[] };

// What a page inside the shell knows about who is signed in. useAccount() returns null
// on pages outside the shell.
type Account = { me: Me; tenantId: string; role: string; canEdit: boolean; isManager: boolean };
const AccountContext = createContext<Account | null>(null);
export const useAccount = () => useContext(AccountContext);

// The current company's industry words (Patient/Guest/Member/... instead of Customer), for any
// page inside the shell. Falls back to the generic defaults outside the shell or before load.
// These are ErpJoy's words too, so the company's own wording (Setup, Words and language) comes on top.
export const useWords = (): Words => {
  const { customer, customers, item, items, order, project } = wordsOf(useIndustry(useAccount()?.tenantId || ''));
  return { customer: w(customer), customers: w(customers), item: w(item), items: w(items), order: w(order), project: w(project) };
};

// Each page wraps itself in the shell, so the account is kept here between pages.
// A page shown after the first then draws at once and checks the account again quietly.
// Switching company reloads the page, which clears this.
let cached: { userId: string; me: Me; at: number } | null = null;
// Moving between pages is a client-side change, so the account checked moments ago is still
// right. It is asked again quietly once this old (the database checks every call regardless).
const RECHECK_AFTER = 60_000;
// A full page load (a refresh, a link opened in a new tab) draws the shell at once from the account this tab
// saw last, then checks it quietly. Per tab only (sessionStorage), cleared on sign-out or a different person.
const ME_KEY = 'getly:me';
const saveCached = () => { try { if (cached) sessionStorage.setItem(ME_KEY, JSON.stringify({ userId: cached.userId, me: cached.me })); } catch { /* blocked storage: no fast start */ } };
const clearCached = () => { cached = null; try { sessionStorage.removeItem(ME_KEY); } catch { /* nothing to clear */ } };
const restoreCached = () => {
  if (cached) return;
  try {
    const saved = JSON.parse(sessionStorage.getItem(ME_KEY) || 'null');
    // Only for the same company this tab is opening (switching company reloads the page)
    if (saved?.userId && saved?.me?.tenant && (!savedCompanyId() || saved.me.tenant.id === savedCompanyId())) cached = { userId: saved.userId, me: saved.me, at: 0 };
  } catch { /* unreadable: load normally */ }
};

// The sidebar scroll position is tracked per module, not globally
// This prevents the sidebar from scrolling when switching between modules
let sidebarScrollMap: Record<string, number> = {};
// Whether this account is a platform admin (asked once per page load; the link only shows for them)
let platformAdmin: boolean | null = null;
const COLLAPSED_KEY = 'getly:sidebar-collapsed';
const MORE_KEY = 'getly:sidebar-more';
const INDUSTRIES_KEY = 'getly:sidebar-industries';
const INDUSTRY_PICK_KEY = 'getly:sidebar-industry';
let industryList: CatalogIndustry[] | null = null;
type IndustryPage = { title: string; href: string };
const industryPages: Record<string, IndustryPage[]> = {};
const industryPicked = { sector: '', code: '' };

const initials = (text: string) =>
  text.split(/[\s@._-]+/).filter(Boolean).slice(0, 2).map((part) => part[0]?.toUpperCase()).join('') || '?';

// Checked on each full load: someone who has an authenticator but hasn't entered this sign-in's
// code goes to /mfa. A failed check lets the page show; the database gate is what insists.
let twoFactorReason = '';
const needsTwoFactor = async (tenantId: string) => {
  try {
    const supabase = getSupabase();
    const { data: level } = await supabase.auth.mfa.getAuthenticatorAssuranceLevel();
    if (level?.currentLevel === 'aal2') return false;
    twoFactorReason = '';
    // A sign-in that still owes its code
    if (level?.nextLevel === 'aal2') return true;
    // No authenticator yet, but this role must use one (set on the Access page, enforced by the
    // database gate): send them to set it up instead of letting pages fail
    const { data: required } = await supabase.rpc('my_mfa_required', { p_tenant: tenantId });
    if (required === true) { twoFactorReason = '&reason=required'; return true; }
    // An automatic response (Security, Automatic responses) asked for a 2-step code after an alert
    const { data: held } = await supabase.rpc('my_two_step_hold', { p_tenant: tenantId });
    if (held === true) { twoFactorReason = '&reason=required'; return true; }
    return false;
  } catch {
    return false;
  }
};

// One sign-in at a time (migration 8766): true when this person has since signed in on another device. The database
// refuses this sign-in anyway; this explains it. For the newest sign-in, the same call ends the older ones.
const signedInElsewhere = async (tenantId: string) => {
  try {
    const { data } = await getSupabase().rpc('my_signin_state', { p_tenant: tenantId });
    return data === 'replaced';
  } catch {
    return false;
  }
};

const ROLE_NAMES: Record<string, string> = { owner: 'Owner', admin: 'Admin', member: 'Member', viewer: 'Viewer' };

export default function AppShell({ children }: { children: ReactNode }) {
  const router = useRouter();
  const [me, setMe] = useState<Me | null>(() => cached?.me || null);
  // Before the first paint (so the skeleton never flashes), but after hydration so server and client agree
  useLayoutEffect(() => {
    if (me) return;
    restoreCached();
    if (cached?.me) setMe(cached.me);
  }, []);
  const [error, setError] = useState('');
  const [collapsed, setCollapsed] = useState(false);
  const [drawer, setDrawer] = useState(false);
  const [help, setHelp] = useState(false);
  // Product help drawer (migration 892): articles for this page, search, contact support
  const [helpDrawer, setHelpDrawer] = useState(false);
  // Someone on a temporary access link (migration 8810) gets a small frame of their own instead of the full app
  const [guestSignIn, setGuest] = useState(false);
  const [staffOnly, setStaffOnly] = useState(false);
  const guest = guestSignIn || Boolean(me?.user.guest);

  useEffect(() => {
    const load = async () => {
      // A session refresh on load can stall inside the auth client and leave the skeleton up
      // forever. If it hasn't answered in 8s, reload once (a fresh load finds the new token).
      const stall = setTimeout(() => {
        try {
          if (sessionStorage.getItem('getly:boot-retry')) return;
          sessionStorage.setItem('getly:boot-retry', '1');
        } catch { return; }
        window.location.reload();
      }, 8000);
      const { data } = await getSupabase().auth.getSession().finally(() => clearTimeout(stall));
      try { sessionStorage.removeItem('getly:boot-retry'); } catch {}
      if (!data.session) {
        clearCached();
        return router.replace(`/login?next=${encodeURIComponent(router.asPath)}`);
      }
      if ((data.session.user.app_metadata as any)?.temp_access) setGuest(true);
      // Never show one person's account to another who signed in on the same tab
      if (cached && cached.userId !== data.session.user.id) {
        clearCached();
        setMe(null);
      }

      // Just checked on an earlier page: nothing to ask
      if (cached && Date.now() - cached.at < RECHECK_AFTER) return;

      try {
        const account = await boot(savedCompanyId()) as Me;
        if (!account.tenant) {
          clearCached();
          // ErpJoy's own staff may have no company. The admin page checks them itself.
          if (router.pathname.startsWith('/dashboard/platform')) {
            const { data: staff, error: unsure } = await getSupabase().rpc('platform_admin_me');
            if (unsure) throw unsure;
            if (staff === true) return setStaffOnly(true);
          }
          return router.replace('/start');
        }
        rememberCompany(account.tenant.id);
        // The company's own wording. Never holds the page up: a failed check keeps what this device has
        refreshWords(account.tenant.id, () => rpc<LiveWords>('core', 'words_live')).catch(() => undefined);
        // Two-factor: a sign-in that still owes its code, or a company that asks everyone for one,
        // goes to /mfa (outside the shell, so it is always reachable and nobody is locked out)
        if (!(await guestSession()) && await needsTwoFactor(account.tenant.id)) {
          clearCached();
          return router.replace(`/mfa?next=${encodeURIComponent(router.asPath)}${twoFactorReason}`);
        }
        // After the two-step check, so a sign-in that still owes its code never ends another one
        if (await signedInElsewhere(account.tenant.id)) {
          clearCached();
          // This device only: the default would also end the newer sign-in
          await getSupabase().auth.signOut({ scope: 'local' });
          return router.replace('/login?elsewhere=1');
        }
        cached = { userId: data.session.user.id, me: account, at: Date.now() };
        saveCached();
        setMe(account);
      } catch (err: any) {
        if (err.status === 401) {
          clearCached();
          return router.replace('/login');
        }
        // A failed quiet check leaves the page that is already shown
        if (!cached) setError(err.message);
      }
    };
    load();
  }, []);

  // Read before paint so a collapsed sidebar doesn't flash open
  useIsoLayoutEffect(() => {
    setCollapsed(store.get(COLLAPSED_KEY, false));
  }, []);

  const toggleSidebar = () => {
    if (window.matchMedia('(max-width: 900px)').matches) return setDrawer((open) => !open);
    setCollapsed((now) => {
      store.set(COLLAPSED_KEY, !now);
      return !now;
    });
  };

  // Escape closes the phone menu
  useEffect(() => {
    if (!drawer) return;
    const key = (event: KeyboardEvent) => {
      if (event.key === 'Escape') setDrawer(false);
    };
    window.addEventListener('keydown', key);
    return () => window.removeEventListener('keydown', key);
  }, [drawer]);

  const showHelp = useCallback(() => setHelp(true), []);
  const showHelpDrawer = useCallback(() => { setDrawer(false); setHelpDrawer(true); }, []);
  useShortcuts({ onHelp: showHelp });

  // Remember pages for the palette's "Recent" group
  useEffect(() => {
    const page = PAGE_INDEX.find(({ path }) => path === router.pathname);
    if (page && me) rememberRecent({ id: page.id, title: page.title, hint: page.hint === 'App' ? undefined : page.hint, icon: page.icon, path: page.path });
  }, [router.pathname, Boolean(me)]);

  // "?new=1" opens the page's own "New ..." form, then tidies the address
  useEffect(() => {
    if (!me || router.query.new !== '1') return;
    let tries = 0;
    const timer = setInterval(() => {
      tries += 1;
      const button = Array.from(document.querySelectorAll<HTMLButtonElement>('#main .page-head button.primary'))
        .find((item) => !item.disabled && /^(New|Add)\b/.test(ownWords(item.textContent?.trim() || '')));
      if (button || tries > 50) {
        clearInterval(timer);
        button?.click();
        const url = new URL(window.location.href);
        url.searchParams.delete('new');
        router.replace(`${url.pathname}${url.search}${url.hash}`, undefined, { shallow: true, scroll: false });
      }
    }, 100);
    return () => clearInterval(timer);
  }, [Boolean(me), router.query.new]);

  // A company that requires SSO: a password session for its email domain is signed out and sent to SSO
  useEffect(() => {
    if (!me || guest) return;
    getSupabase().schema('integrations').rpc('sso_session_ok').then(async ({ data, error }) => {
      if (error || data !== false) return;
      clearCached();
      await getSupabase().auth.signOut();
      router.replace('/login?sso_required=1');
    });
  }, [Boolean(me)]);

  const signOut = async () => {
    clearCached();
    await getSupabase().auth.signOut();
    router.replace('/login');
  };

  if (error) {
    return (
      <div className="auth">
        <div className="card auth-card">
          <h1>We couldn&apos;t open your account</h1>
          <p className="error">{error}</p>
          <div className="form-actions"><button className="primary" onClick={() => window.location.reload()}>Try again</button></div>
        </div>
      </div>
    );
  }

  if (staffOnly) return <StaffShell onSignOut={signOut}>{children}</StaffShell>;
  if (!me && !guest) return <ShellSkeleton collapsed={collapsed} />;
  if (!me) return <GuestShell><Skeleton height={200} /></GuestShell>;

  const role = me.tenant.role;
  const account: Account = {
    me,
    tenantId: me.tenant.id,
    role,
    canEdit: role !== 'viewer',
    isManager: role === 'owner' || role === 'admin'
  };

  if (guest) return <AccountContext.Provider value={account}><GuestShell>{children}</GuestShell></AccountContext.Provider>;

  return (
    <AccountContext.Provider value={account}>
      <a href="#main" className="skip-link">Skip to content</a>
      <div className={`shell ${collapsed ? 'is-collapsed' : ''} ${drawer ? 'drawer-open' : ''}`}>
        <Sidebar me={me} collapsed={collapsed} onNavigate={() => setDrawer(false)} onHelp={showHelpDrawer} />
        <div className="sidebar-scrim" onClick={() => setDrawer(false)} aria-hidden="true" />
        <div className="shell-body">
          <TopBar me={me} onToggle={toggleSidebar} drawer={drawer} onHelp={showHelp} onHelpDrawer={showHelpDrawer} onSignOut={signOut} />
          <div className="shell-scroll">
            <main id="main" tabIndex={-1} className={`page ${role === 'viewer' ? 'read-only' : ''}`}><WordsPreviewBar /><SupportBanner /><SendingBanner tenantId={me.tenant.id} /><TrialBanner tenantId={me.tenant.id} /><ModuleGate tenantId={me.tenant.id} role={role}>{children}</ModuleGate><ModuleTemplates tenantId={me.tenant.id} /></main>
          </div>
        </div>
      </div>
      <CommandPalette onShortcuts={showHelp} />
      {help && <ShortcutsSheet onClose={() => setHelp(false)} />}
      <HelpDrawer open={helpDrawer} onClose={() => setHelpDrawer(false)} onShortcuts={showHelp} />
    </AccountContext.Provider>
  );
}

// useLayoutEffect warns during the server render, where it can't run anyway
const useIsoLayoutEffect = typeof window === 'undefined' ? useEffect : useLayoutEffect;

function Sidebar({ me, collapsed, onNavigate, onHelp }: { me: Me; collapsed: boolean; onNavigate: () => void; onHelp: () => void }) {
  const router = useRouter();
  const { pathname } = router;
  const scroller = useRef<HTMLElement>(null);
  const current = productFor(pathname);
  const section = sectionFor(pathname, current);

  useIsoLayoutEffect(() => {
    if (scroller.current) {
      const moduleKey = current?.key || 'default';
      scroller.current.scrollTop = sidebarScrollMap[moduleKey] || 0;
    }
  }, [current?.key]);

  // Modules the company chose in the Setup Assistant come first; the rest fold away under "More"
  const chosen = useFocusModules(me.tenant.id);
  const [showMore, setShowMore] = useState(false);
  useEffect(() => { try { setShowMore(window.localStorage.getItem(MORE_KEY) === '1'); } catch { /* preference only */ } }, []);
  const toggleMore = () => { const next = !showMore; setShowMore(next); try { window.localStorage.setItem(MORE_KEY, next ? '1' : '0'); } catch { /* preference only */ } };
  // Only modules the company has switched on that this person's role can open
  const allowed = useAllowedModules(me.tenant.id);
  const modState = useModuleState(me.tenant.id);
  // On the free plan, modules it doesn't cover stay in the menu with a lock (they open as a preview)
  const planLocked = (p: NavProduct) => isProductPlanLocked(p, modState);
  const shows = (p: NavProduct) => canSee(p.key, allowed) && fitsIndustry(p, modState) && (isProductOn(p, modState) || planLocked(p));
  const [topGroupAll, ...restAll] = NAV_GROUPS;
  const topGroup = { ...topGroupAll, items: topGroupAll.items.filter(shows) };
  const restGroups = restAll.map((g) => ({ ...g, items: g.items.filter(shows) }));
  const adminLinks = NAV_ADMIN.filter(shows);
  // The company's own links (Setup > Company links); an ErpJoy page shows only if this person can open its module
  const companyLinks = useCompanyLinks(me.tenant.id, me.user.email).filter(({ url }) => {
    const owner = isAppPage(url) ? productFor(url.split('?')[0]) : undefined;
    return !owner || shows(owner);
  });
  const focusList = chosen.length
    ? chosen.map((key) => restGroups.flatMap((g) => g.items).find((p) => p.key === key)).filter((p): p is NavProduct => !!p)
    : [];
  const focused = new Set(focusList.map((p) => p.key));
  const others = restGroups.map((g) => ({ ...g, items: g.items.filter((p) => !focused.has(p.key)) })).filter((g) => g.items.length);
  const currentHidden = !!current && others.some((g) => g.items.some((p) => p.key === current.key));
  const moreOpen = !focusList.length || showMore || currentHidden;
  const otherCount = others.reduce((n, g) => n + g.items.length, 0);

  const [isPlatform, setIsPlatform] = useState(platformAdmin === true);
  useEffect(() => {
    if (platformAdmin !== null) { setIsPlatform(platformAdmin); return; }
    getSupabase().schema('public').rpc('platform_admin_me').then(
      ({ data }) => { platformAdmin = data === true; setIsPlatform(platformAdmin); },
      () => { /* the link is optional */ }
    );
  }, []);

  const chooseCompany = (id: string) => {
    if (id === 'new') router.push('/start?new=1');
    else openCompany(id);
  };

  const link = (product: NavProduct) => {
    const active = current?.key === product.key;
    return (
      <li key={product.key}>
        <Link
          href={product.path}
          className={`side-link ${active ? 'is-active' : ''}`}
          aria-current={active && pathname === product.path ? 'page' : undefined}
          data-tip={planLocked(product) ? `${w(product.name)} (locked)` : w(product.name)}
          onClick={onNavigate}
        >
          <Icon name={product.icon} />
          <span className="side-label">{w(product.name)}</span>
          {planLocked(product) && <Icon name="lock" size={13} className="side-lock" label="Locked on the free plan" />}
        </Link>
        {active && !collapsed && <Sections product={product.sections ? { ...product, sections: product.sections.filter(({ needs }) => !needs || canSee(needs, allowed)) } : product} section={section?.path} onNavigate={onNavigate} />}
      </li>
    );
  };

  return (
    <aside className="sidebar" id="sidebar" aria-label="Main menu">
      <div className="sidebar-top">
        <BrandLockup />
        <div className="company-switch" title="Switch company">
          <span className="company-avatar" aria-hidden="true">{initials(me.tenant.name)}</span>
          <span className="company-text">
            <strong>{me.tenant.name}</strong>
            <small>{ROLE_NAMES[me.tenant.role] || me.tenant.role}</small>
          </span>
          <Icon name="chevrons-up-down" size={16} className="company-caret" />
          <select aria-label="Company" value={me.tenant.id} onChange={(e) => chooseCompany(e.target.value)}>
            {me.tenants.map(({ id, name }) => <option key={id} value={id}>{name}</option>)}
            <option value="new">Add a company…</option>
          </select>
        </div>
      </div>

      <SetupBar tenantId={me.tenant.id} onNavigate={onNavigate} />

      <nav className="sidebar-nav" ref={scroller} onScroll={(e) => {
        const moduleKey = current?.key || 'default';
        sidebarScrollMap[moduleKey] = e.currentTarget.scrollTop;
      }}>
        <div className="side-group" key="top"><ul>{topGroup.items.map(link)}</ul></div>
        {focusList.length > 0 && (
          <div className="side-group" key="focus">
            <div className="side-group-label">Your modules</div>
            <ul>{focusList.map(link)}</ul>
            <ul>
              <li>
                <button type="button" className="side-link side-more" data-tip={moreOpen ? 'Fewer modules' : 'All modules'} aria-expanded={moreOpen} onClick={toggleMore}>
                  <Icon name="chevron-down" className={moreOpen ? 'flip' : undefined} />
                  <span className="side-label">{moreOpen ? 'Show fewer' : `More modules (${otherCount})`}</span>
                </button>
              </li>
            </ul>
          </div>
        )}
        {companyLinks.length > 0 && (
          <div className="side-group" key="company-links">
            <div className="side-group-label">Company links</div>
            <ul>{companyLinks.map((l) => {
              const inside = <><Icon name={l.icon} /><span className="side-label">{l.name}</span></>;
              return (
                <li key={l.id}>
                  {isAppPage(l.url) && !l.new_tab
                    ? <Link href={l.url} className="side-link" data-tip={l.name} onClick={onNavigate}>{inside}</Link>
                    : <a href={l.url} className="side-link" data-tip={l.name} onClick={onNavigate}
                        {...(l.new_tab ? { target: '_blank', rel: 'noopener noreferrer' } : { rel: 'noreferrer' })}>{inside}{l.new_tab && <span className="sr-only"> (opens a new tab)</span>}</a>}
                </li>
              );
            })}</ul>
          </div>
        )}
        {moreOpen && <IndustriesGroup collapsed={collapsed} onNavigate={onNavigate} shows={shows} />}
        {moreOpen && others.map((group) => (
          <div className="side-group" key={group.label}>
            <div className="side-group-label">{w(group.label)}</div>
            <ul>{group.items.map(link)}</ul>
          </div>
        ))}
        <div className="side-group" key="admin">
          <div className="side-group-label">Admin</div>
          <ul>
            {adminLinks.map(link)}
            {isPlatform && (
              <li>
                <Link href="/dashboard/platform" className={`side-link ${pathname.startsWith('/dashboard/platform') ? 'is-active' : ''}`}
                  aria-current={pathname === '/dashboard/platform' ? 'page' : undefined} data-tip="Platform admin" onClick={onNavigate}>
                  <Icon name="governance" />
                  <span className="side-label">Platform admin</span>
                </Link>
              </li>
            )}
          </ul>
        </div>
      </nav>

      <div className="sidebar-foot">
        <ul>
          {NAV_FOOT.map(link)}
          <li>
            <button type="button" className="side-link always" data-tip="Help" onClick={onHelp}>
              <Icon name="help" />
              <span className="side-label">Help</span>
            </button>
          </li>
        </ul>
      </div>
    </aside>
  );
}

// Red bar while a platform admin is in a company on a read-only support view (migration 483)
function SupportBanner() {
  const [s, setS] = useState<{ company: string; ends_at: string } | null>(null);
  useEffect(() => {
    if (platformAdmin === false) return;
    getSupabase().schema('public').rpc('platform_support_current').then(({ data }) => setS(data || null), () => setS(null));
  }, []);
  if (!s) return null;
  const end = async () => {
    await getSupabase().schema('public').rpc('platform_support_end');
    window.location.href = '/dashboard/platform';
  };
  const until = new Date(s.ends_at).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
  return (
    <div role="alert" style={{ background: 'var(--danger, #b42318)', color: '#fff', padding: '8px 12px', borderRadius: 8, marginBottom: 12, display: 'flex', gap: 12, alignItems: 'center', flexWrap: 'wrap' }}>
      <strong>Support view of {s.company}</strong>
      <span>Read-only. Ends at {until}. The company can see this visit in their access log.</span>
      <button className="small" onClick={end} style={{ marginLeft: 'auto' }}>End support view</button>
    </div>
  );
}

// Every industry pack, grouped by sector; an industry expands to its own pages and modules
function IndustriesGroup({ collapsed, onNavigate, shows }: { collapsed: boolean; onNavigate: () => void; shows: (p: NavProduct) => boolean }) {
  const { asPath } = useRouter();
  const [list, setList] = useState<CatalogIndustry[]>(industryList || []);
  const [open, setOpen] = useState(false);
  const [sector, setSectorState] = useState(industryPicked.sector);
  const [code, setCodeState] = useState(industryPicked.code);
  const [pagesAll, setPages] = useState<IndustryPage[] | undefined>(industryPages[industryPicked.code]);
  const remember = () => { try { window.localStorage.setItem(INDUSTRY_PICK_KEY, JSON.stringify(industryPicked)); } catch { /* preference only */ } };
  const setSector = (s: string) => { industryPicked.sector = s; setSectorState(s); remember(); };
  const setCode = (c: string) => { industryPicked.code = c; setCodeState(c); remember(); };

  useEffect(() => {
    try {
      setOpen(window.localStorage.getItem(INDUSTRIES_KEY) === '1');
      if (industryPicked.sector || industryPicked.code) return;
      const saved = JSON.parse(window.localStorage.getItem(INDUSTRY_PICK_KEY) || '{}');
      if (typeof saved.sector === 'string') { industryPicked.sector = saved.sector; setSectorState(saved.sector); }
      if (typeof saved.code === 'string') { industryPicked.code = saved.code; setCodeState(saved.code); }
    } catch { /* preference only */ }
  }, []);
  useEffect(() => {
    if (industryList) return;
    industryCatalog().then((c) => { industryList = c.industries; setList(c.industries); }, () => { /* the group is optional */ });
  }, []);
  useEffect(() => {
    if (!code) return;
    if (industryPages[code]) { setPages(industryPages[code]); return; }
    setPages(undefined);
    let live = true;
    industryPack(code).then(
      (p) => { industryPages[code] = p?.workflow_links || []; if (live) setPages(industryPages[code]); },
      () => { if (live) setPages([]); }
    );
    return () => { live = false; };
  }, [code]);

  if (!list.length) return null;
  const sectors = list.map((i) => i.sector).filter((s, n, all) => all.indexOf(s) === n).sort();
  const toggle = () => { const next = !open; setOpen(next); try { window.localStorage.setItem(INDUSTRIES_KEY, next ? '1' : '0'); } catch { /* preference only */ } };
  const here = (href: string) => asPath === href || asPath.split('?')[0] === href;

  const industryItems = (i: CatalogIndustry) => {
    // only switched-on modules and pages this person's role can open
    const modules = i.modules.map((key) => ALL_PRODUCTS.find((p) => p.key === key)).filter((p): p is NavProduct => !!p && shows(p));
    const pages = (pagesAll || []).filter((w) => { const owner = productFor(w.href.split('?')[0]); return !owner || shows(owner); });
    // several checklist steps share one page; light up only the first
    const links = [...(pages || []).map((w) => w.href), ...modules.map((p) => p.path)];
    const activeAt = links.findIndex(here);
    const pageCount = (pages || []).length;
    return (
      <ul className="side-sections nested">
        {pages === undefined && <li className="side-sub muted">Loading…</li>}
        {(pages || []).map((w, n) => (
          <li key={w.href + w.title}>
            <Link href={w.href} className={`side-sub ${activeAt === n ? 'is-active' : ''}`} aria-current={activeAt === n ? 'page' : undefined} onClick={onNavigate}>{w.title}</Link>
          </li>
        ))}
        {modules.map((p, n) => (
          <li key={p.key}>
            <Link href={p.path} className={`side-sub side-sub-module ${activeAt === pageCount + n ? 'is-active' : ''}`} aria-current={activeAt === pageCount + n ? 'page' : undefined} onClick={onNavigate}>
              <Icon name={p.icon} size={14} />{w(p.name)}
            </Link>
          </li>
        ))}
      </ul>
    );
  };

  return (
    <div className="side-group" key="industries">
      <div className="side-group-label">Industries</div>
      <ul>
        <li>
          <button type="button" className="side-link side-more" data-tip={`Industries (${list.length})`} aria-expanded={open} onClick={toggle}>
            <Icon name="chevron-down" className={open ? 'flip' : undefined} />
            <span className="side-label">{open ? 'Hide industries' : `All industries (${list.length})`}</span>
          </button>
          {open && !collapsed && (
            <ul className="side-sections">
              {sectors.map((name) => {
                const items = list.filter((i) => i.sector === name).sort((a, b) => a.name.localeCompare(b.name));
                const expanded = sector === name;
                return (
                  <li key={name}>
                    <button type="button" className={`side-sub is-group side-sub-button ${expanded ? 'is-open' : ''}`} aria-expanded={expanded} onClick={() => setSector(expanded ? '' : name)}>
                      {name} ({items.length})
                    </button>
                    {expanded && (
                      <ul className="side-sections nested">
                        {items.map((i) => (
                          <li key={i.code}>
                            <button type="button" className={`side-sub is-group side-sub-button ${code === i.code ? 'is-open' : ''}`}
                              aria-expanded={code === i.code} title={i.summary} onClick={() => setCode(code === i.code ? '' : i.code)}>
                              {i.name}
                            </button>
                            {code === i.code && industryItems(i)}
                          </li>
                        ))}
                      </ul>
                    )}
                  </li>
                );
              })}
            </ul>
          )}
        </li>
      </ul>
    </div>
  );
}

function Sections({ product, section, onNavigate }: { product: NavProduct; section?: string; onNavigate: () => void }) {
  if (product.groups) {
    const open = groupFor(product, section ? { name: '', path: section } : undefined);
    return (
      <ul className="side-sections">
        {product.groups.map((group) => (
          <li key={group.name}>
            <Link href={group.sections[0].path} className={`side-sub is-group ${group === open ? 'is-open' : ''}`} onClick={onNavigate}>
              {w(group.name)}
            </Link>
            {group === open && (
              <ul className="side-sections nested">
                {group.sections.map(({ name, path }) => (
                  <li key={path}>
                    <Link href={path} className={`side-sub ${section === path ? 'is-active' : ''}`} aria-current={section === path ? 'page' : undefined} onClick={onNavigate}>{w(name)}</Link>
                  </li>
                ))}
              </ul>
            )}
          </li>
        ))}
      </ul>
    );
  }
  if (!product.sections?.length) return null;
  return (
    <ul className="side-sections">
      {product.sections.map(({ name, path }) => (
        <li key={path}>
          <Link href={path} className={`side-sub ${section === path ? 'is-active' : ''}`} aria-current={section === path ? 'page' : undefined} onClick={onNavigate}>{w(name)}</Link>
        </li>
      ))}
    </ul>
  );
}

// "Set up your account, 4/7 completed", until everything is done. Then it shows once
// with a small celebration and is gone on the next visit.
function SetupBar({ tenantId, onNavigate }: { tenantId: string; onNavigate: () => void }) {
  const setup = useSetup(tenantId);
  const box = useRef<HTMLAnchorElement>(null);

  useEffect(() => {
    if (setup.complete && !setup.finished && finishSetup(tenantId)) {
      // Wait a beat so it lands after the page has drawn
      setTimeout(() => celebrate({ from: box.current }), 300);
    }
  }, [setup.complete]);

  const showing = setup.total > 0 && !setup.hidden && (!setup.finished || setup.justFinished);
  if (!showing) return null;
  const percent = Math.round((setup.done / setup.total) * 100);

  return (
    <Link href="/dashboard/today#setup" className={`setup-bar ${setup.complete ? 'is-complete' : ''}`} ref={box} onClick={onNavigate} data-tip={`Setup ${setup.done}/${setup.total}`}>
      <span className="setup-bar-text">
        <strong>{setup.complete ? 'You’re all set' : 'Set up your account'}</strong>
        <small>{setup.done}/{setup.total} completed</small>
      </span>
      <span className="setup-line" role="progressbar" aria-label="Setup progress" aria-valuemin={0} aria-valuemax={setup.total} aria-valuenow={setup.done}>
        <span style={{ width: `${percent}%` }} />
      </span>
    </Link>
  );
}

function TopBar({ me, onToggle, drawer, onHelp, onHelpDrawer, onSignOut }: {
  me: Me;
  onToggle: () => void;
  drawer: boolean;
  onHelp: () => void;
  onHelpDrawer: () => void;
  onSignOut: () => void;
}) {
  const { pathname } = useRouter();
  const product = productFor(pathname);
  const section = sectionFor(pathname, product);
  const explainKey = explainModuleFor(pathname, product?.key);
  const [mod, setMod] = useState('Ctrl');
  useEffect(() => setMod(isMac() ? '⌘' : 'Ctrl'), []);

  return (
    <header className="topbar app-topbar">
      <button type="button" className="icon-button sidebar-toggle always" aria-label="Show or hide the menu" aria-controls="sidebar" aria-expanded={drawer} onClick={onToggle}>
        <Icon name="sidebar" />
      </button>
      <div className="crumbs" aria-label="You are here">
        {product && (
          <Link href={product.path} className="crumb">
            <Icon name={product.icon} size={16} />
            <span>{w(product.name)}</span>
          </Link>
        )}
        {section && section.path !== product?.path && (
          <>
            <Icon name="chevron-right" size={14} className="crumb-sep" />
            <span className="crumb is-current">{w(section.name)}</span>
          </>
        )}
      </div>
      <button type="button" className="search-trigger always" onClick={() => openPalette()}>
        <Icon name="search" size={16} />
        <span className="search-label">Search or jump to…</span>
        <kbd className="kbd">{mod} K</kbd>
      </button>
      <div className="topbar-actions">
        {explainKey && <ExplainButton key={explainKey} module={explainKey} />}
        <Link href="/dashboard/assistant" className={`button ghost assistant-button ${pathname === '/dashboard/assistant' ? 'is-active' : ''}`} title="Assistant">
          <Icon name="assistant" size={16} />
          <span className="assistant-label">Assistant</span>
        </Link>
        <NotificationBell />
        <ThemeMenu />
        <AccountMenu me={me} onHelp={onHelp} onHelpDrawer={onHelpDrawer} onSignOut={onSignOut} />
      </div>
    </header>
  );
}

const THEMES: { pref: ThemePref; label: string; icon: string }[] = [
  { pref: 'light', label: 'Light', icon: 'sun' },
  { pref: 'dark', label: 'Dark', icon: 'moon' },
  { pref: 'system', label: 'System', icon: 'monitor' }
];

function useThemePref() {
  const [pref, setPref] = useState<ThemePref>('system');
  useEffect(() => {
    setPref(getThemePref());
    return onThemeChange(setPref);
  }, []);
  return pref;
}

function ThemeMenu() {
  const pref = useThemePref();
  const [open, setOpen] = useState(false);
  const box = useRef<HTMLDivElement>(null);
  useDismiss(open, box, () => setOpen(false));
  const shown = pref === 'system' ? 'monitor' : resolveTheme(pref) === 'dark' ? 'moon' : 'sun';

  return (
    <div className="popover-wrap" ref={box}>
      <button type="button" className="icon-button always" aria-label={`Theme: ${pref}`} aria-expanded={open} title="Theme" onClick={() => setOpen(!open)}>
        <Icon name={shown} />
      </button>
      {open && (
        <div className="popover menu" role="group" aria-label="Theme">
          {THEMES.map(({ pref: value, label, icon }) => (
            <button
              key={value}
              type="button"
              className={`menu-item always ${pref === value ? 'is-selected' : ''}`}
              aria-pressed={pref === value}
              onClick={() => { setThemePref(value); setOpen(false); }}
            >
              <Icon name={icon} size={16} />
              <span>{label}</span>
              {pref === value && <Icon name="check" size={16} className="menu-check" />}
            </button>
          ))}
        </div>
      )}
    </div>
  );
}

function AccountMenu({ me, onHelp, onHelpDrawer, onSignOut }: { me: Me; onHelp: () => void; onHelpDrawer: () => void; onSignOut: () => void }) {
  const [open, setOpen] = useState(false);
  const box = useRef<HTMLDivElement>(null);
  useDismiss(open, box, () => setOpen(false));

  return (
    <div className="popover-wrap" ref={box}>
      <button type="button" className="avatar-button always" aria-label="Your account" aria-expanded={open} onClick={() => setOpen(!open)}>
        <span className="avatar">{initials(me.user.email)}</span>
      </button>
      {open && (
        <div className="popover menu account-menu">
          <div className="menu-head">
            <span className="avatar is-large">{initials(me.user.email)}</span>
            <div>
              <strong>{me.user.email}</strong>
              <small>{me.tenant.name} · {ROLE_NAMES[me.tenant.role] || me.tenant.role}</small>
            </div>
          </div>
          <div className="menu-sep" />
          <Link href="/dashboard/team" className="menu-item" onClick={() => setOpen(false)}><Icon name="settings" size={16} /><span>Team and settings</span></Link>
          <button type="button" className="menu-item always" onClick={() => { setOpen(false); onHelpDrawer(); }}><Icon name="help" size={16} /><span>Help and support</span></button>
          <button type="button" className="menu-item always" onClick={() => { setOpen(false); onHelp(); }}><Icon name="keyboard" size={16} /><span>Keyboard shortcuts</span></button>
          <div className="menu-install"><InstallAppButton /></div>
          <div className="menu-sep" />
          <button type="button" className="menu-item always" onClick={onSignOut}><Icon name="logout" size={16} /><span>Sign out</span></button>
        </div>
      )}
    </div>
  );
}

function ShellSkeleton({ collapsed }: { collapsed: boolean }) {
  return (
    <div className={`shell is-loading ${collapsed ? 'is-collapsed' : ''}`} aria-busy="true">
      <aside className="sidebar" aria-hidden="true">
        <div className="sidebar-top">
          <div className="company-switch">
            <Skeleton width={32} height={32} radius={8} />
            <span className="company-text"><Skeleton width={110} height={12} /><Skeleton width={60} height={10} style={{ marginTop: 6 }} /></span>
          </div>
        </div>
        <div className="sidebar-nav">
          {Array.from({ length: 10 }, (_, n) => (
            <div className="side-link" key={n}><Skeleton width={18} height={18} radius={5} /><span className="side-label"><Skeleton width={`${50 + ((n * 37) % 40)}%`} height={11} /></span></div>
          ))}
        </div>
      </aside>
      <div className="shell-body">
        <header className="topbar app-topbar" aria-hidden="true">
          <Skeleton width={28} height={28} radius={8} />
          <Skeleton width={140} height={12} />
          <div className="search-trigger is-skeleton"><Skeleton width="60%" height={12} /></div>
        </header>
        <div className="shell-scroll">
          <main className="page"><SkeletonPage /></main>
        </div>
      </div>
    </div>
  );
}
