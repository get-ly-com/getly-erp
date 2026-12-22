import ErrorNotice from '@/components/ErrorNotice';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import Icon from '@/components/Icon';
import EmptyState from '@/components/EmptyState';
import Skeleton, { SkeletonStats } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { accessApi, ACTIONS, Grant, RoleDraft, SCOPES, TIERS } from '@/lib/access';
import useSubmit from '@/lib/useSubmit';
import CountryRulesCard from '@/components/access/CountryRulesCard';
import DeviceRuleCard from '@/components/access/DeviceRuleCard';
import SetupOffersCard from '@/components/access/SetupOffersCard';
import SupportRequestsCard from '@/components/access/SupportRequestsCard';
import a from '@/styles/access.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';
import AccessWhoCan from '@/components/AccessWhoCan';
import SecurityPosture from '@/components/SecurityPosture';
import AccessLevelsAlerts from '@/components/AccessLevelsAlerts';

// Access Brain: roles, people, controls, reviews and the access log for the open company.
export default function Access() {
  return <AppShell><AccessApp /></AppShell>;
}

const TABS = [['brain', 'Brain'], ['roles', 'Roles'], ['people', 'People'], ['teams', 'Teams'], ['agents', 'Agents'], ['controls', 'Controls'], ['reviews', 'Reviews'], ['log', 'Log']] as const;
type Tab = typeof TABS[number][0];

function AccessApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<Tab>('brain');
  const { busy, run: once } = useSubmit();

  const load = async () => {
    try {
      setData(await accessApi.overview());
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  // One action at a time; reload after each so the page always shows the database
  const run = (action: () => Promise<unknown>, done?: string) => once(async () => {
    try {
      await action();
      if (done) toast.success(done);
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  if (!data) {
    return error ? (
      <div className="stack">
        <div className="page-head"><div><h1>Access</h1></div></div>
        <ErrorNotice title="Access settings didn’t load" message={error} onRetry={load} />
      </div>
    ) : (
      <div className="stack" role="status" aria-label="Loading access">
        <Skeleton width={180} height={28} />
        <SkeletonStats count={4} />
        <Skeleton width="100%" height={220} />
      </div>
    );
  }

  const ctx = { data, run, busy, reload: load };
  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Access</h1>
          <p className="muted">
            Who can do what, in every module. Base roles from the Team page still apply; custom roles, overrides and
            controls here add to them, and a deny always wins.
          </p>
        </div>
        {!data.can_manage && <span className="badge">Your role: {data.my_role}</span>}
      </div>
      {data.can_manage && <SupportRequestsCard />}
      {data.can_manage && <SetupOffersCard />}
      <div className="tabs" role="tablist">
        {TABS.filter(([key]) => data.can_manage || ['brain', 'controls'].includes(key)).map(([key, label]) => (
          <button key={key} type="button" role="tab" aria-selected={tab === key} className={tab === key ? 'active' : ''} onClick={() => setTab(key)}>{label}</button>
        ))}
      </div>
      {tab === 'brain' && <BrainTab {...ctx} />}
      {tab === 'roles' && <RolesTab {...ctx} />}
      {tab === 'people' && <PeopleTab {...ctx} />}
      {tab === 'teams' && <TeamsTab {...ctx} />}
      {tab === 'agents' && <AgentsTab {...ctx} />}
      {tab === 'controls' && <ControlsTab {...ctx} />}
      {tab === 'reviews' && <ReviewsTab {...ctx} />}
      {tab === 'log' && <LogTab {...ctx} />}
    </div>
  );
}

type Ctx = { data: any; run: (action: () => Promise<unknown>, done?: string) => void; busy: boolean; reload: () => Promise<void> };

// ------------------------------------------------------------------ Brain: advisor + explain
function BrainTab({ data }: Ctx) {
  const [findings, setFindings] = useState<any[] | null>(null);
  const [who, setWho] = useState(data.members[0]?.user_id || '');
  const [key, setKey] = useState('accounting.approve');
  const [answer, setAnswer] = useState<any>(null);
  const [mine, setMine] = useState<any>(null);

  useEffect(() => {
    if (data.can_manage) accessApi.advisor().then(setFindings).catch((err) => toast.error(err.message));
    else accessApi.me().then(setMine).catch(() => undefined);
  }, [data.can_manage]);

  const explain = async (event: FormEvent) => {
    event.preventDefault();
    try { setAnswer(await accessApi.explain(who, key)); } catch (err: any) { toast.error(err.message); }
  };

  if (!data.can_manage) {
    return (
      <div className="card">
        <div className={a.section}>
          <h2>Your access</h2>
          <p className="muted">You can use {mine ? mine.allowed.length : '…'} of {data.catalogue.length} permissions. Need more for a task? Ask on the Controls tab.</p>
          {mine && <div className={a.pills}>{mine.allowed.slice(0, 80).map((k: string) => <span key={k} className="chip">{k}</span>)}</div>}
        </div>
      </div>
    );
  }

  const critical = (findings || []).filter((f) => f.severity === 'critical').length;
  return (
    <div className="stack">
      <div className={a.kpis}>
        <div className={a.kpi}><strong>{data.members.length}</strong><span>People</span></div>
        <div className={a.kpi}><strong>{data.roles.length}</strong><span>Custom roles</span></div>
        <div className={a.kpi}><strong>{data.catalogue.length}</strong><span>Permissions in {new Set(data.catalogue.map((p: any) => p.module)).size} modules</span></div>
        <div className={a.kpi}><strong>{data.requests.filter((r: any) => r.status === 'pending').length}</strong><span>Requests waiting</span></div>
        <div className={a.kpi}><strong className={critical ? a.no : ''}>{findings ? findings.length : '…'}</strong><span>Things the brain flagged</span></div>
      </div>

      <SecurityPosture />

      <AccessLevelsAlerts />

      <div className="card">
        <div className={a.section}>
          <h2>What the brain found</h2>
          <p className="muted">Toxic combinations, unused access, too many owners, bulk exports, blocked attempts, after-hours work and open break-glass sessions.</p>
          {findings === null ? <Skeleton width="100%" height={60} /> : findings.length === 0 ? (
            <p className="notice">Nothing to fix right now.</p>
          ) : (
            <div className={a.findings}>
              {findings.map((f, i) => (
                <div key={i} className={a.finding}>
                  <span className={`${a.sev} ${a[f.severity]}`}>{f.severity}</span>
                  <strong>{f.title}{f.email ? ` · ${f.email}` : ''}</strong>
                  <p>{f.detail}. Fix: {f.fix}.</p>
                </div>
              ))}
            </div>
          )}
        </div>

        <div className={a.section}>
          <h2>Why can (or can&apos;t) someone do this?</h2>
          <form onSubmit={explain} className={a.row}>
            <label>Person
              <select value={who} onChange={(e) => setWho(e.target.value)}>
                {data.members.map((m: any) => <option key={m.user_id} value={m.user_id}>{m.email}</option>)}
              </select>
            </label>
            <label>Permission
              <select value={key} onChange={(e) => setKey(e.target.value)}>
                {data.catalogue.map((p: any) => <option key={p.key} value={p.key}>{p.key}</option>)}
              </select>
            </label>
            <button className="primary">Explain</button>
          </form>
          {answer && (
            <div>
              <div className={`${a.verdict} ${answer.allowed ? a.yes : a.no}`}>{answer.allowed ? 'Allowed' : 'Not allowed'}</div>
              <p className="muted">{answer.why}</p>
              <div className={a.rules}>
                {answer.rules.map((r: any, i: number) => (
                  <div key={i} className={a.rule}>
                    <span className={`badge ${r.effect === 'deny' ? 'rejected' : 'approved'}`}>{r.effect}</span>
                    <code>{r.pattern}</code><span className="muted">{r.scope} · {r.source}</span>
                  </div>
                ))}
              </div>
            </div>
          )}
        </div>

        <AccessWhoCan catalogue={data.catalogue} initialKey="accounting.approve" />
      </div>
    </div>
  );
}

// ------------------------------------------------------------------ Roles: matrix editor, AI draft, templates
const blank = (): RoleDraft => ({ name: '', description: '', tier: 'staff', inherits_from: null, mfa_required: false, grants: [], fields: [] });

function RolesTab({ data, run, busy }: Ctx) {
  const [draft, setDraft] = useState<RoleDraft>(blank());
  const [title, setTitle] = useState('');
  const [scope, setScope] = useState('company');
  const modules = useMemo(() => Array.from(new Set<string>(data.catalogue.map((p: any) => p.module))), [data.catalogue]);

  const pick = (role: any) => setDraft({
    id: role.id, name: role.name, description: role.description || '', tier: role.tier, inherits_from: role.inherits_from,
    mfa_required: role.mfa_required, grants: role.grants, fields: role.fields
  });

  const parent = data.roles.find((r: any) => r.id === draft.inherits_from);
  const stateOf = (key: string): 'allow' | 'deny' | 'inherited' | '' => {
    const own = draft.grants.find((g) => g.key === key || g.key === `${key.split('.')[0]}.*` || g.key === '*');
    if (own) return own.effect;
    if (parent?.grants.some((g: Grant) => g.effect === 'allow' && (g.key === key || g.key === `${key.split('.')[0]}.*` || g.key === '*'))) return 'inherited';
    return '';
  };

  // click cycles: nothing -> allow -> deny -> nothing (wildcards are expanded first)
  const toggle = (key: string) => {
    const mod = key.split('.')[0];
    let grants = draft.grants.flatMap((g) => g.key === `${mod}.*` ? ACTIONS.map((act) => ({ ...g, key: `${mod}.${act}` })) : [g]);
    const cur = grants.find((g) => g.key === key);
    grants = grants.filter((g) => g.key !== key);
    if (!cur) grants.push({ key, effect: 'allow', scope });
    else if (cur.effect === 'allow') grants.push({ key, effect: 'deny', scope: cur.scope });
    setDraft({ ...draft, grants });
  };
  const toggleRow = (mod: string) => {
    const all = ACTIONS.every((act) => stateOf(`${mod}.${act}`) === 'allow');
    const rest = draft.grants.filter((g) => g.key.split('.')[0] !== mod);
    setDraft({ ...draft, grants: all ? rest : [...rest, { key: `${mod}.*`, effect: 'allow', scope }] });
  };

  const suggest = async (event: FormEvent) => {
    event.preventDefault();
    try {
      const s = await accessApi.suggest(title);
      setDraft({ ...s, grants: s.grants || [], fields: s.fields || [] });
      toast.success('Draft ready', { detail: `${(s.grants || []).length} permissions${(s as any).ai ? ' (drafted by AI)' : ''}. Check them, then save.` });
    } catch (err: any) { toast.error(err.message); }
  };

  const save = () => run(async () => {
    const id = await accessApi.saveRole(draft);
    setDraft({ ...draft, id });
  }, 'Role saved');

  return (
    <div className="stack">
      <div className="card">
        <div className={a.row}>
          <form onSubmit={suggest} className={a.row} style={{ flex: '2 1 360px' }}>
            <label>Draft a role from a job title
              <input required placeholder="e.g. Warehouse supervisor, Karachi" value={title} onChange={(e) => setTitle(e.target.value)} />
            </label>
            <button className="primary"><Icon name="plus" size={16} />Draft role</button>
          </form>
          <label style={{ flex: '1 1 200px' }}>Install an industry pack
            <select value="" onChange={(e) => {
              const v = e.target.value;
              if (!v) return;
              run(() => (v === '__own__' ? accessApi.installIndustryRoles() : accessApi.installTemplate(v)), 'Roles added');
            }}>
              <option value="">Choose…</option>
              <option value="__own__">Your industry: Supervisor, Customer desk, Operations, Billing, Staff</option>
              {data.templates.map((t: string) => <option key={t} value={t}>{t}</option>)}
            </select>
          </label>
        </div>
      </div>

      <div className={a.grid}>
        <div className="card">
          <div className={a.roleList}>
            <button className={`${a.roleItem} ${!draft.id ? a.on : ''}`} onClick={() => setDraft(blank())}><span><Icon name="plus" size={14} /> New role</span></button>
            {data.roles.map((r: any) => (
              <button key={r.id} className={`${a.roleItem} ${draft.id === r.id ? a.on : ''}`} onClick={() => pick(r)}>
                <span>{r.name}<div className={a.roleMeta}>{TIERS.find(([k]) => k === r.tier)?.[1]} · {r.grants.length} rules</div></span>
                <span className="count-pill">{r.members}</span>
              </button>
            ))}
          </div>
        </div>

        <div className="card stack">
          <div className="form-grid">
            <label>Name<input value={draft.name} onChange={(e) => setDraft({ ...draft, name: e.target.value })} /></label>
            <label>Level
              <select value={draft.tier} onChange={(e) => setDraft({ ...draft, tier: e.target.value })}>
                {TIERS.map(([k, l]) => <option key={k} value={k}>{l}</option>)}
              </select>
            </label>
            <label>Builds on
              <select value={draft.inherits_from || ''} onChange={(e) => setDraft({ ...draft, inherits_from: e.target.value || null })}>
                <option value="">Nothing</option>
                {data.roles.filter((r: any) => r.id !== draft.id).map((r: any) => <option key={r.id} value={r.id}>{r.name}</option>)}
              </select>
            </label>
            <label>Reach for new ticks
              <select value={scope} onChange={(e) => setScope(e.target.value)}>{SCOPES.map((s) => <option key={s}>{s}</option>)}</select>
            </label>
            <label style={{ flexDirection: 'row', alignItems: 'center', gap: 8 }}>
              <input type="checkbox" checked={!!draft.mfa_required} onChange={(e) => setDraft({ ...draft, mfa_required: e.target.checked })} />
              Require two-step sign-in
            </label>
          </div>
          <label>Description<input value={draft.description || ''} onChange={(e) => setDraft({ ...draft, description: e.target.value })} /></label>

          <div className={a.legend}>
            <span><span className={`${a.cell} ${a.allow}`}>✓</span> allow</span>
            <span><span className={`${a.cell} ${a.deny}`}>✕</span> deny (beats allow)</span>
            <span><span className={`${a.cell} ${a.inherited}`}>·</span> from the role it builds on</span>
            <span>Click a cell to cycle; click a module name to tick its whole row.</span>
          </div>
          <div className={`table-wrap ${a.matrix}`}>
            <table>
              <thead><tr><th>Module</th>{ACTIONS.map((act) => <th key={act}>{act}</th>)}</tr></thead>
              <tbody>
                {modules.map((mod) => (
                  <tr key={mod}>
                    <td><button className="ghost small" onClick={() => toggleRow(mod)}>{mod}</button></td>
                    {ACTIONS.map((act) => {
                      const k = `${mod}.${act}`;
                      const st = stateOf(k);
                      return (
                        <td key={act}>
                          <button aria-label={`${k}: ${st || 'not given'}`} className={`${a.cell} ${st ? a[st] : ''}`} onClick={() => toggle(k)}>
                            {st === 'allow' ? '✓' : st === 'deny' ? '✕' : st === 'inherited' ? '·' : ''}
                          </button>
                        </td>
                      );
                    })}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>

          <FieldRules draft={draft} setDraft={setDraft} modules={modules} />

          <div className="form-actions">
            <button className="primary" disabled={busy || draft.name.trim().length < 2} onClick={save}>Save role</button>
            {draft.id && (
              <button className="ghost danger" disabled={busy}
                onClick={async () => (await confirmDialog(`Delete the role "${draft.name}"? Everyone holding it loses it.`)) && run(async () => { await accessApi.deleteRole(draft.id!); setDraft(blank()); }, 'Role deleted')}>
                Delete role
              </button>
            )}
            <span className="muted">{draft.grants.length} rules</span>
          </div>
        </div>
      </div>
    </div>
  );
}

function FieldRules({ draft, setDraft, modules }: { draft: RoleDraft; setDraft: (d: RoleDraft) => void; modules: string[] }) {
  const [f, setF] = useState({ module: 'hr', field: 'salary', mode: 'hide' as const });
  return (
    <div className={a.section}>
      <h2>Field security</h2>
      <p className="muted">Hide, mask or lock single fields such as salary, cost price or bank account number.</p>
      <div className={a.pills}>
        {draft.fields.map((x, i) => (
          <span key={i} className="chip">{x.module}.{x.field}: {x.mode}
            <button className="ghost small" aria-label="Remove" onClick={() => setDraft({ ...draft, fields: draft.fields.filter((_, j) => j !== i) })}>×</button>
          </span>
        ))}
      </div>
      <div className={a.row}>
        <label>Module<select value={f.module} onChange={(e) => setF({ ...f, module: e.target.value })}>{modules.map((m) => <option key={m}>{m}</option>)}</select></label>
        <label>Field<input value={f.field} onChange={(e) => setF({ ...f, field: e.target.value })} /></label>
        <label>Rule<select value={f.mode} onChange={(e) => setF({ ...f, mode: e.target.value as any })}><option value="hide">hide</option><option value="mask">mask</option><option value="read">read only</option></select></label>
        <button className="ghost" onClick={() => f.field.trim() && setDraft({ ...draft, fields: [...draft.fields.filter((x) => !(x.module === f.module && x.field === f.field)), { ...f, field: f.field.trim() }] })}>Add field rule</button>
      </div>
    </div>
  );
}

// ------------------------------------------------------------------ People: roles, overrides, view-as
function PeopleTab({ data, run, busy }: Ctx) {
  const [who, setWho] = useState<string>(data.members[0]?.user_id || '');
  const [role, setRole] = useState('');
  const [until, setUntil] = useState('');
  const [ov, setOv] = useState({ key: data.catalogue[0]?.key || '', effect: 'deny', reason: '', expires: '' });
  const [view, setView] = useState<any[] | null>(null);
  const [q, setQ] = useState('');
  const member = data.members.find((m: any) => m.user_id === who);
  const people = data.members.filter((m: any) => !q.trim() || `${m.email} ${m.base_role}`.toLowerCase().includes(q.trim().toLowerCase()));

  useEffect(() => {
    setView(null);
    if (who) accessApi.viewAs(who).then(setView).catch((err) => toast.error(err.message));
  }, [who, data]);

  return (
    <div className={a.grid}>
      <div className="card">
        {data.members.length > 6 && <input type="search" aria-label="Search people" placeholder="Search by email or role" value={q} onChange={(e) => setQ(e.target.value)} />}
        <p className="sr-only" role="status" aria-live="polite">{people.length} of {data.members.length} people shown</p>
        {people.length === 0 && <p className="muted">No one matches. <button type="button" className="ghost small" onClick={() => setQ('')}>Clear search</button></p>}
        <div className={a.roleList}>
          {people.map((m: any) => (
            <button key={m.user_id} type="button" aria-pressed={who === m.user_id} className={`${a.roleItem} ${who === m.user_id ? a.on : ''}`} onClick={() => setWho(m.user_id)}>
              <span>{m.email}<div className={a.roleMeta}>{m.base_role}{m.roles.length ? ` + ${m.roles.length} roles` : ''}{m.last_used ? ` · active ${formatDate(m.last_used)}` : ''}</div></span>
            </button>
          ))}
        </div>
      </div>
      {member && (
        <div className="card">
          <div className={a.section}>
            <h2>{member.email}</h2>
            <p className="muted">Base role <strong>{member.base_role}</strong> (change it on the Team page).</p>
            <div className={a.pills}>
              {member.roles.map((r: any) => (
                <span key={r.id} className="chip">{r.name}{r.valid_until ? ` until ${formatDate(r.valid_until)}` : ''}
                  <button className="ghost small" aria-label={`Remove ${r.name}`} disabled={busy} onClick={() => run(() => accessApi.assign(who, r.id, null, true), 'Role removed')}>×</button>
                </span>
              ))}
            </div>
            <div className={a.row}>
              <label>Give a role
                <select value={role} onChange={(e) => setRole(e.target.value)}>
                  <option value="">Choose…</option>
                  {data.roles.map((r: any) => <option key={r.id} value={r.id}>{r.name}</option>)}
                </select>
              </label>
              <label>Ends (optional)<input type="date" value={until} onChange={(e) => setUntil(e.target.value)} /></label>
              <button className="primary" disabled={busy || !role} onClick={() => run(() => accessApi.assign(who, role, until || null), 'Role given')}>Give role</button>
            </div>
          </div>

          <div className={a.section}>
            <h2>Exceptions for this person</h2>
            {member.overrides.map((o: any) => (
              <div key={o.key} className={a.rule}>
                <span className={`badge ${o.effect === 'deny' ? 'rejected' : 'approved'}`}>{o.effect}</span><code>{o.key}</code>
                <span className="muted">{o.reason || ''}{o.expires_at ? ` · until ${formatDate(o.expires_at)}` : ''}</span>
                <button className="ghost small" disabled={busy} onClick={() => run(() => accessApi.override(who, o.key, null), 'Exception removed')}>Remove</button>
              </div>
            ))}
            <div className={a.row}>
              <label>Permission<select value={ov.key} onChange={(e) => setOv({ ...ov, key: e.target.value })}>{data.catalogue.map((p: any) => <option key={p.key}>{p.key}</option>)}</select></label>
              <label>Rule<select value={ov.effect} onChange={(e) => setOv({ ...ov, effect: e.target.value })}><option value="deny">deny</option><option value="allow">allow</option></select></label>
              <label>Reason<input value={ov.reason} onChange={(e) => setOv({ ...ov, reason: e.target.value })} /></label>
              <label>Ends<input type="date" value={ov.expires} onChange={(e) => setOv({ ...ov, expires: e.target.value })} /></label>
              <button className="ghost" disabled={busy} onClick={() => run(() => accessApi.override(who, ov.key, ov.effect as any, ov.reason, ov.expires || null), 'Exception saved')}>Add exception</button>
            </div>
          </div>

          <div className={a.section}>
            <h2>See the app as {member.email}</h2>
            {!view ? <Skeleton width="100%" height={80} /> : (
              <>
                <p className="muted">{view.filter((v) => v.allowed).length} of {view.length} permissions.</p>
                <div className={`table-wrap ${a.matrix}`}>
                  <table>
                    <thead><tr><th>Module</th>{ACTIONS.map((act) => <th key={act}>{act}</th>)}</tr></thead>
                    <tbody>
                      {Array.from(new Set(view.map((v) => v.key.split('.')[0]))).map((mod) => (
                        <tr key={mod}><td>{mod}</td>
                          {ACTIONS.map((act) => {
                            const v = view.find((x) => x.key === `${mod}.${act}`);
                            return <td key={act} title={v?.sources?.join('\n')}><span className={`${a.cell} ${v?.allowed ? a.allow : ''}`} style={{ display: 'inline-grid', placeItems: 'center' }}>{v?.allowed ? (v.scope || '✓').slice(0, 2) : ''}</span></td>;
                          })}
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              </>
            )}
          </div>
        </div>
      )}
    </div>
  );
}

// ------------------------------------------------------------------ Controls: JIT, delegation, SoD, break-glass, policy
function ControlsTab({ data, run, busy }: Ctx) {
  const [req, setReq] = useState({ key: data.catalogue[0]?.key || '', hours: 2, reason: '' });
  const [del, setDel] = useState({ to: '', ends: '', reason: '' });
  const [sod, setSod] = useState({ a: 'spend.create', b: 'spend.approve', name: '', severity: 'high', mode: 'report' });
  const [glass, setGlass] = useState({ reason: '', minutes: 60 });
  const pol = data.policy || {};
  const [policy, setPolicy] = useState({
    work_hours_from: pol.work_hours_from ?? '', work_hours_to: pol.work_hours_to ?? '', timezone: pol.timezone || 'Asia/Karachi',
    ip_allow: (pol.ip_allow || []).join(', '), session_minutes: pol.session_minutes || 720, export_alert_per_hour: pol.export_alert_per_hour || 20,
    mfa_tiers: pol.mfa_tiers || ['super_admin', 'admin'], mfa_enforced: !!pol.mfa_enforced
  });
  const keys = data.catalogue.map((p: any) => p.key);

  return (
    <div className="card">
      <div className={a.section}>
        <h2>Ask for extra access</h2>
        <p className="muted">For a few hours only. An owner or admin approves; it ends on its own.</p>
        <div className={a.row}>
          <label>Permission<select value={req.key} onChange={(e) => setReq({ ...req, key: e.target.value })}>{keys.map((k: string) => <option key={k}>{k}</option>)}</select></label>
          <label>Hours<input type="number" min={1} max={72} value={req.hours} onChange={(e) => setReq({ ...req, hours: Number(e.target.value) })} /></label>
          <label>Why<input value={req.reason} onChange={(e) => setReq({ ...req, reason: e.target.value })} /></label>
          <button className="primary" disabled={busy || req.reason.trim().length < 5} onClick={() => run(() => accessApi.request(req.key, req.hours, req.reason), 'Request sent')}>Ask</button>
        </div>
        {data.requests.map((r: any) => (
          <div key={r.id} className={a.rule}>
            <span className={`badge ${r.status}`}>{r.status}</span><code>{r.key}</code>
            <span className="muted">{r.email} · {r.hours}h · {r.reason}{r.expires_at ? ` · ends ${formatDate(r.expires_at)}` : ''}</span>
            {data.can_manage && r.status === 'pending' && (
              <>
                <button className="small primary" disabled={busy} onClick={() => run(() => accessApi.decide(r.id, true), 'Approved')}>Approve</button>
                <button className="small ghost" disabled={busy} onClick={() => run(() => accessApi.decide(r.id, false), 'Rejected')}>Reject</button>
              </>
            )}
          </div>
        ))}
      </div>

      <div className={a.section}>
        <h2>Cover for me</h2>
        <p className="muted">Hand your access to a colleague while you are away (up to 90 days).</p>
        <div className={a.row}>
          <label>Colleague<select value={del.to} onChange={(e) => setDel({ ...del, to: e.target.value })}><option value="">Choose…</option>{data.members.map((m: any) => <option key={m.user_id} value={m.user_id}>{m.email}</option>)}</select></label>
          <label>Until<input type="date" value={del.ends} onChange={(e) => setDel({ ...del, ends: e.target.value })} /></label>
          <label>Note<input value={del.reason} onChange={(e) => setDel({ ...del, reason: e.target.value })} /></label>
          <button className="ghost" disabled={busy || !del.to || !del.ends} onClick={() => run(() => accessApi.delegate(del.to, new Date(del.ends + 'T23:59:00').toISOString(), del.reason), 'Delegated')}>Delegate</button>
        </div>
        {data.delegations.map((d: any) => (
          <div key={d.id} className={a.rule}>
            <span className="badge active">active</span><span>{d.from} → {d.to} until {formatDate(d.ends_at)}</span>
            <button className="small ghost" disabled={busy} onClick={() => run(() => accessApi.revokeDelegation(d.id), 'Ended')}>End</button>
          </div>
        ))}
      </div>

      {data.can_manage && (
        <>
          <div className={a.section}>
            <h2>Segregation of duties</h2>
            <p className="muted">Pairs one person should never hold together. Report flags them on the Brain tab; Block stops the role from being given.</p>
            {data.sod.map((s: any) => (
              <div key={s.id} className={a.rule}>
                <span className={`${a.sev} ${a[s.severity]}`}>{s.severity}</span><strong>{s.name}</strong>
                <code>{s.key_a} + {s.key_b}</code><span className="badge">{s.mode}</span>
                <button className="small ghost" disabled={busy} onClick={() => run(() => accessApi.saveSod(s.key_a, s.key_b, s.name, s.severity, s.mode === 'block' ? 'report' : 'block'))}>{s.mode === 'block' ? 'Only report' : 'Block'}</button>
                <button className="small ghost danger" disabled={busy} onClick={() => run(() => accessApi.saveSod(s.key_a, s.key_b, s.name, s.severity, s.mode, true), 'Rule removed')}>Remove</button>
              </div>
            ))}
            <div className={a.row}>
              <label>First<select value={sod.a} onChange={(e) => setSod({ ...sod, a: e.target.value })}>{keys.map((k: string) => <option key={k}>{k}</option>)}</select></label>
              <label>Second<select value={sod.b} onChange={(e) => setSod({ ...sod, b: e.target.value })}>{keys.map((k: string) => <option key={k}>{k}</option>)}</select></label>
              <label>Name<input value={sod.name} placeholder="Create and pay vendors" onChange={(e) => setSod({ ...sod, name: e.target.value })} /></label>
              <label>Severity<select value={sod.severity} onChange={(e) => setSod({ ...sod, severity: e.target.value })}>{['low', 'medium', 'high', 'critical'].map((x) => <option key={x}>{x}</option>)}</select></label>
              <label>Mode<select value={sod.mode} onChange={(e) => setSod({ ...sod, mode: e.target.value })}><option value="report">report</option><option value="block">block</option></select></label>
              <button className="ghost" disabled={busy || !sod.name.trim()} onClick={() => run(() => accessApi.saveSod(sod.a, sod.b, sod.name, sod.severity, sod.mode), 'Rule saved')}>Add rule</button>
            </div>
          </div>

          <div className={a.section}>
            <h2>Break-glass</h2>
            <p className="muted">Emergency full access for you, for up to 4 hours. Everyone sees it on the Brain tab and in the log.</p>
            {data.break_glass.map((b: any) => (
              <div key={b.id} className={a.rule}>
                <span className={`${a.sev} ${a.critical}`}>open</span><span>{b.email}: {b.reason} · ends {formatDate(b.ends_at)}</span>
                <button className="small ghost" disabled={busy} onClick={() => run(() => accessApi.closeBreakGlass(b.id), 'Closed')}>Close</button>
              </div>
            ))}
            <div className={a.row}>
              <label>Reason<input value={glass.reason} onChange={(e) => setGlass({ ...glass, reason: e.target.value })} /></label>
              <label>Minutes<input type="number" min={5} max={240} value={glass.minutes} onChange={(e) => setGlass({ ...glass, minutes: Number(e.target.value) })} /></label>
              <button className="ghost danger" disabled={busy || glass.reason.trim().length < 10}
                onClick={async () => (await confirmDialog('Open break-glass? It is recorded and shown to every admin.')) && run(() => accessApi.breakGlass(glass.reason, glass.minutes), 'Break-glass open')}>Open break-glass</button>
            </div>
          </div>

          <div className={a.section}>
            <h2>Security policy</h2>
            <div className="form-grid">
              <label>Work hours from<input type="number" min={0} max={23} value={policy.work_hours_from} onChange={(e) => setPolicy({ ...policy, work_hours_from: e.target.value })} /></label>
              <label>Work hours to<input type="number" min={1} max={24} value={policy.work_hours_to} onChange={(e) => setPolicy({ ...policy, work_hours_to: e.target.value })} /></label>
              <label>Time zone<input value={policy.timezone} onChange={(e) => setPolicy({ ...policy, timezone: e.target.value })} /></label>
              <label>Session length (minutes)<input type="number" min={15} value={policy.session_minutes} onChange={(e) => setPolicy({ ...policy, session_minutes: Number(e.target.value) })} /></label>
              <label>Alert after exports per hour<input type="number" min={1} value={policy.export_alert_per_hour} onChange={(e) => setPolicy({ ...policy, export_alert_per_hour: Number(e.target.value) })} /></label>
              <label>Allowed IP addresses<input placeholder="Empty = any" value={policy.ip_allow} onChange={(e) => setPolicy({ ...policy, ip_allow: e.target.value })} /></label>
            </div>
            <p className="muted">
              Owners are never blocked by the address list or work hours, so a wrong setting can always be fixed. Addresses can be
              single (203.0.113.7) or ranges (203.0.113.0/24). To block addresses or people, or change lockouts, open{' '}
              <a href="/dashboard/security/signin-protection">Sign-in protection</a>.
            </p>
            <div className={a.pills}>
              Two-step sign-in for:
              {TIERS.map(([k, l]) => (
                <label key={k} style={{ flexDirection: 'row', gap: 6, alignItems: 'center' }}>
                  <input type="checkbox" checked={policy.mfa_tiers.includes(k)}
                    onChange={(e) => setPolicy({ ...policy, mfa_tiers: e.target.checked ? [...policy.mfa_tiers, k] : policy.mfa_tiers.filter((x: string) => x !== k) })} />{l}
                </label>
              ))}
            </div>
            {data.my_role === 'owner' && (
              <label style={{ flexDirection: 'row', alignItems: 'center', gap: 8 }}>
                <input type="checkbox" checked={policy.mfa_enforced} onChange={(e) => setPolicy({ ...policy, mfa_enforced: e.target.checked })} />
                Enforce two-step sign-in now (people in the chosen levels, or holding a role that requires it, are blocked until they verify on the <a href="/dashboard/security">Security page</a>; owners who have not set it up are exempt)
              </label>
            )}
            <div className="form-actions">
              <button className="primary" disabled={busy} onClick={() => run(() => accessApi.savePolicy({
                ...policy, ...(data.my_role === 'owner' ? {} : { mfa_enforced: undefined }), ip_allow: policy.ip_allow.split(',').map((s: string) => s.trim()).filter(Boolean)
              }), 'Policy saved')}>Save policy</button>
              {data.my_role === 'owner' && (
                <button className="ghost danger" disabled={busy}
                  onClick={async () => (await confirmDialog(pol.frozen ? 'Unfreeze access for everyone?' : 'Freeze access? Everyone except owners is locked out of permission checks.')) && run(() => accessApi.savePolicy({ frozen: !pol.frozen }), pol.frozen ? 'Unfrozen' : 'Frozen')}>
                  {pol.frozen ? 'Unfreeze access' : 'Freeze all access'}
                </button>
              )}
            </div>
          </div>

          {data.my_role === 'owner' && <CountryRulesCard />}
          {data.my_role === 'owner' && <DeviceRuleCard />}
        </>
      )}
    </div>
  );
}

// ------------------------------------------------------------------ Reviews
function ReviewsTab({ data, run, busy }: Ctx) {
  const [name, setName] = useState('');
  const [scope, setScope] = useState('all');
  const [due, setDue] = useState('');
  const [reviewer, setReviewer] = useState('');
  const [repeat, setRepeat] = useState('');
  const [meta, setMeta] = useState<Record<string, any>>({});
  const [mine, setMine] = useState<any[]>([]);
  const canManage = !!data.can_manage;
  useEffect(() => {
    let live = true;
    (canManage ? accessApi.reviewMeta().then((rows) => Object.fromEntries((rows || []).map((m: any) => [m.id, m]))) : Promise.resolve({}))
      .then((m) => { if (live) setMeta(m); }).catch(() => undefined);
    accessApi.myReviews().then((rows) => { if (live) setMine(rows || []); }).catch(() => undefined);
    return () => { live = false; };
  }, [data.reviews, canManage]);
  const decide = (review: string, user: string, decision: 'keep' | 'revoke') =>
    run(() => accessApi.reviewDecide(review, user, decision));
  const SCOPE_LABEL: Record<string, string> = { all: 'Everyone', admins: 'Admins and owners', sensitive: 'Admins and anyone with sensitive access' };
  return (
    <div className="card">
      {mine.filter((r) => !data.reviews.some((x: any) => x.id === r.id)).map((r) => (
        <div key={r.id} className={a.section}>
          <h2>{r.name} <span className="badge open">assigned to you</span></h2>
          {r.due_at && <p className="muted">Due {formatDate(r.due_at)}</p>}
          <div className="table-wrap"><table>
            <thead><tr><th>Person</th><th>Base role</th><th>Roles</th><th className="num">Sensitive</th><th>Decision</th></tr></thead>
            <tbody>{r.lines.map((l: any) => (
              <tr key={l.user_id}><td>{l.email}</td><td>{l.snapshot.base_role}</td><td>{l.snapshot.roles.join(', ') || '—'}</td>
                <td className="num">{l.snapshot.sensitive}</td>
                <td>{l.decision ? <span className={`badge ${l.decision === 'keep' ? 'approved' : 'rejected'}`}>{l.decision}</span> : (
                  <span className="row-actions">
                    <button className="small ghost" disabled={busy} onClick={() => decide(r.id, l.user_id, 'keep')}>Keep</button>
                    <button className="small ghost danger" disabled={busy} onClick={() => decide(r.id, l.user_id, 'revoke')}>Revoke</button>
                  </span>)}</td></tr>
            ))}</tbody>
          </table></div>
        </div>
      ))}
      {canManage && (
        <div className={a.section}>
          <h2>Access reviews</h2>
          <p className="muted">Take a snapshot of access, then keep or revoke each person. Revoke removes their custom roles and allow-exceptions and drops their base role to viewer. Only an owner can revoke an admin, and owners cannot be revoked here.</p>
          <div className={a.row}>
            <label>Name<input placeholder={`Q${Math.floor(new Date().getMonth() / 3) + 1} access review`} value={name} onChange={(e) => setName(e.target.value)} /></label>
            <label>Who to review
              <select value={scope} onChange={(e) => setScope(e.target.value)}>
                {Object.entries(SCOPE_LABEL).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
              </select></label>
            <label>Due date<input type="date" value={due} onChange={(e) => setDue(e.target.value)} /></label>
            <label>Reviewer
              <select value={reviewer} onChange={(e) => setReviewer(e.target.value)}>
                <option value="">Any owner or admin</option>
                {data.members.map((m: any) => <option key={m.user_id} value={m.user_id}>{m.email}</option>)}
              </select></label>
            <label>Repeat
              <select value={repeat} onChange={(e) => setRepeat(e.target.value)}>
                <option value="">Do not repeat</option><option value="90">Every 90 days</option>
                <option value="180">Every 180 days</option><option value="365">Every year</option>
              </select></label>
            <button className="primary" disabled={busy}
              onClick={() => run(() => accessApi.startReview(name, { scope, due, reviewer, repeat: repeat ? Number(repeat) : undefined }), 'Review started')}>Start review</button>
          </div>
        </div>
      )}
      {canManage && data.reviews.map((r: any) => {
        const m = meta[r.id];
        return (
          <div key={r.id} className={a.section}>
            <h2>{r.name} <span className={`badge ${r.status}`}>{r.status}</span>{m?.overdue && <span className="badge rejected">overdue</span>}</h2>
            {m && <p className="muted">{SCOPE_LABEL[m.scope] || m.scope}{m.due_at ? ` · due ${formatDate(m.due_at)}` : ''}{m.reviewer ? ` · reviewer ${m.reviewer}` : ''}{m.repeat_days ? ` · repeats every ${m.repeat_days} days` : ''}</p>}
            <div className="table-wrap">
              <table>
                <thead><tr><th>Person</th><th>Base role</th><th>Roles</th><th className="num">Permissions</th><th className="num">Sensitive</th><th>Decision</th></tr></thead>
                <tbody>
                  {r.lines.map((l: any) => (
                    <tr key={l.user_id}>
                      <td>{l.email}</td><td>{l.snapshot.base_role}</td><td>{l.snapshot.roles.join(', ') || '—'}</td>
                      <td className="num">{l.snapshot.allowed}</td><td className="num">{l.snapshot.sensitive}</td>
                      <td>{l.decision ? <span className={`badge ${l.decision === 'keep' ? 'approved' : 'rejected'}`}>{l.decision}</span> : r.status === 'open' && (
                        <span className="row-actions">
                          <button className="small ghost" disabled={busy} onClick={() => decide(r.id, l.user_id, 'keep')}>Keep</button>
                          <button className="small ghost danger" disabled={busy} onClick={() => decide(r.id, l.user_id, 'revoke')}>Revoke</button>
                        </span>
                      )}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </div>
        );
      })}
    </div>
  );
}

// ------------------------------------------------------------------ Log
function LogTab({ data }: Ctx) {
  return (
    <div className="card">
      <p className="muted">The last 100 access events. This log cannot be edited or deleted.</p>
      <div className="table-wrap">
        <table>
          <thead><tr><th>When</th><th>Who</th><th>What</th><th>Permission</th><th>About</th></tr></thead>
          <tbody>
            {data.events.length === 0 && <tr><td colSpan={5} className="muted">No access events yet. Grants, denials and break-glass use appear here as they happen.</td></tr>}
            {data.events.map((e: any, i: number) => (
              <tr key={i}>
                <td>{new Date(e.at).toLocaleString()}</td><td>{e.email || '—'}</td><td>{e.kind.replace(/_/g, ' ')}</td>
                <td>{e.key ? <code>{e.key}</code> : ''}</td><td>{e.target || ''}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </div>
  );
}

// ------------------------------------------------------------------ Teams: branches and teams for team / branch reach
function TeamsTab({ data, run, busy }: Ctx) {
  const [org, setOrg] = useState<any>(null);
  const [name, setName] = useState('');
  const [kind, setKind] = useState<'branch' | 'team'>('team');
  const [parent, setParent] = useState('');
  const load = () => accessApi.org().then(setOrg).catch((err) => toast.error(err.message));
  useEffect(() => { load(); }, []);
  const act = (action: () => Promise<unknown>, done: string) => run(async () => { await action(); await load(); }, done);
  if (!org) return <Skeleton width="100%" height={120} />;
  const branches = org.units.filter((u: any) => u.kind === 'branch');
  const email = (id: string) => data.members.find((m: any) => m.user_id === id)?.email || id;

  return (
    <div className="card">
      <div className={a.section}>
        <h2>Branches and teams</h2>
        <p className="muted">
          A role with reach <strong>team</strong> sees records owned by people in their team; <strong>branch</strong> adds everyone in the
          branch and its teams; <strong>own</strong> is just their own. Owners and admins always see everything. Applies to reading records
          that have an owner (deals, leads, contacts and similar).
        </p>
        <div className={a.row}>
          <label>Name<input value={name} onChange={(e) => setName(e.target.value)} placeholder="Karachi, Sales A…" /></label>
          <label>Type<select value={kind} onChange={(e) => { setKind(e.target.value as any); setParent(''); }}><option value="team">Team</option><option value="branch">Branch</option></select></label>
          {kind === 'team' && (
            <label>Inside branch<select value={parent} onChange={(e) => setParent(e.target.value)}>
              <option value="">None</option>{branches.map((b: any) => <option key={b.id} value={b.id}>{b.name}</option>)}
            </select></label>
          )}
          <button className="primary" disabled={busy || !name.trim()} onClick={() => act(async () => { await accessApi.saveUnit(null, name, kind, kind === 'team' ? parent || null : null); setName(''); }, 'Saved')}>Add</button>
        </div>
      </div>
      {org.units.length === 0 && <p className="muted">Nothing yet. Add a branch or team, then choose who belongs to it.</p>}
      {org.units.map((u: any) => (
        <div key={u.id} className={a.section}>
          <h2>{u.name} <span className="badge">{u.kind}</span>{u.parent_id && <span className="muted"> in {branches.find((b: any) => b.id === u.parent_id)?.name}</span>}</h2>
          <div className={a.pills}>
            {u.members.length === 0 && <span className="muted">No one yet</span>}
            {u.members.map((id: string) => (
              <span key={id} className="chip">{email(id)}
                <button className="ghost small" aria-label={`Remove ${email(id)}`} disabled={busy}
                  onClick={async () => (await confirmDialog(`Remove ${email(id)} from ${u.name}?`)) && act(() => accessApi.setMembers(u.id, u.members.filter((x: string) => x !== id)), 'Updated')}>×</button>
              </span>
            ))}
          </div>
          <div className={a.row}>
            <label>Add a person
              <select value="" onChange={(e) => e.target.value && act(() => accessApi.setMembers(u.id, [...u.members, e.target.value]), 'Added')}>
                <option value="">Choose…</option>
                {data.members.filter((m: any) => !u.members.includes(m.user_id)).map((m: any) => <option key={m.user_id} value={m.user_id}>{m.email}</option>)}
              </select>
            </label>
            <button className="ghost danger" disabled={busy}
              onClick={async () => (await confirmDialog(`Delete ${u.name}? People stay in the company; only the grouping is removed.`)) && act(() => accessApi.deleteUnit(u.id), 'Deleted')}>Delete {u.kind}</button>
          </div>
        </div>
      ))}
    </div>
  );
}

// ------------------------------------------------------------------ Agents: API keys used by integrations and AI agents
const API_RESOURCES = ['contacts', 'invoices', 'items', 'deals', 'leads', 'bookings'];

function AgentsTab({ run, busy }: Ctx) {
  const [keys, setKeys] = useState<any[] | null>(null);
  const [edit, setEdit] = useState<Record<string, { resources: string[]; expires: string }>>({});
  const load = () => accessApi.apiKeys().then(setKeys).catch((err) => toast.error(err.message));
  useEffect(() => { load(); }, []);
  const act = (action: () => Promise<unknown>, done: string) => run(async () => { await action(); await load(); }, done);
  if (!keys) return <Skeleton width="100%" height={120} />;
  const active = keys.filter((k) => !k.revoked_at);
  const day = 86_400_000;
  const stale = (k: any) => !k.last_used_at || Date.now() - new Date(k.last_used_at).getTime() > 60 * day;

  return (
    <div className="card">
      <div className={a.section}>
        <h2>API keys and AI agents</h2>
        <p className="muted">
          Integrations and AI agents sign in with company API keys, which you make on the <a href="/dashboard/api">Developer API</a> page. Here you can limit
          each key to some data, give it an end date, or switch it off. A key stops working when the person who made it stops being an owner or
          admin, and all keys stop when access is frozen.
        </p>
        {active.length === 0 && <p className="muted">No active API keys.</p>}
      </div>
      {keys.map((k) => {
        const e = edit[k.id] || { resources: k.resources || [], expires: k.expires_at ? String(k.expires_at).slice(0, 10) : '' };
        const flags = [
          k.scope === 'write' && !k.expires_at && 'can write and never expires',
          !k.revoked_at && stale(k) && 'not used in 60 days',
          !k.revoked_at && !k.creator_ok && 'maker is no longer an owner or admin, so it is blocked'
        ].filter(Boolean) as string[];
        return (
          <div key={k.id} className={a.section}>
            <h2>{k.name} <span className={`badge ${k.revoked_at ? 'rejected' : 'approved'}`}>{k.revoked_at ? 'revoked' : 'active'}</span>
              <span className="badge">{k.scope === 'write' ? 'read and write' : 'read only'}</span></h2>
            <p className="muted">
              <code>{k.prefix}…</code> · made by {k.created_by || 'unknown'} · {k.requests_7d} requests in 7 days · last used {k.last_used_at ? formatDate(k.last_used_at) : 'never'}
              {k.expires_at ? ` · ends ${formatDate(k.expires_at)}` : ''}
            </p>
            {flags.map((f) => <p key={f} className="notice">{f}</p>)}
            {!k.revoked_at && (
              <>
                <div className={a.pills}>
                  {API_RESOURCES.map((r) => (
                    <label key={r} style={{ flexDirection: 'row', gap: 6, alignItems: 'center' }}>
                      <input type="checkbox" checked={e.resources.includes(r)}
                        onChange={(ev) => setEdit({ ...edit, [k.id]: { ...e, resources: ev.target.checked ? [...e.resources, r] : e.resources.filter((x) => x !== r) } })} />{r}
                    </label>
                  ))}
                  <span className="muted">{e.resources.length === 0 ? 'nothing ticked = all data' : 'only the ticked data'}</span>
                </div>
                <div className={a.row}>
                  <label>Ends (optional)<input type="date" value={e.expires} onChange={(ev) => setEdit({ ...edit, [k.id]: { ...e, expires: ev.target.value } })} /></label>
                  <button className="primary" disabled={busy}
                    onClick={() => act(() => accessApi.updateApiKey(k.id, e.resources, e.expires ? new Date(`${e.expires}T23:59:00`).toISOString() : null), 'Key updated')}>Save limits</button>
                  <button className="ghost danger" disabled={busy}
                    onClick={async () => (await confirmDialog(`Switch off "${k.name}"? Anything using it stops working. This cannot be undone.`)) && act(() => accessApi.updateApiKey(k.id, [], null, true), 'Key switched off')}>Switch off</button>
                </div>
              </>
            )}
          </div>
        );
      })}
    </div>
  );
}
