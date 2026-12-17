import ErrorNotice from '@/components/ErrorNotice';
import PlanLimitNote, { atPlanCap } from '@/components/PlanLimitNote';
import Link from 'next/link';
import { Fragment, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import BusinessFinder from '@/components/BusinessFinder';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/core.module.css';
import Stat from '@/components/ui/Stat';
import x from '@/styles/industryScreens.module.css';

export default function Industries() {
  return <AppShell><IndustriesApp /></AppShell>;
}

// c code, p parent, l level (1 sector, 2 industry, 3 sub-industry), n name, i ISIC section, k pack code, pn pack name
// na NAICS 2022, ne NACE Rev. 2, x true when the sub-industry has its own code (false = uses its industry's code)
type Node = { c: string; p: string | null; l: number; n: string; i: string | null; k: string | null; pn: string | null; na: string | null; ne: string | null; is: string | null; x: boolean };
type Dim = { dim: string; code: string; name: string; note: string | null; multi: boolean };
type Mine = { primary_code: string | null; secondary: string[]; specializations: string[]; dims: Record<string, string | string[]>; updated_at: string };
type Data = { nodes: Node[]; dims: Dim[]; mine: Mine | null; plan: string; trades_limit: number | null };

const DIM_LABEL: Record<string, string> = {
  company_size: 'Company size', business_model: 'Business model', ownership: 'Ownership', legal_structure: 'Legal structure',
  maturity: 'Business stage', geo_scope: 'Where you operate', customer_type: 'Who you sell to', market_served: 'Markets served', capability: 'Cross-industry capabilities'
};
const DIM_ORDER = ['company_size', 'business_model', 'customer_type', 'market_served', 'geo_scope', 'ownership', 'legal_structure', 'maturity', 'capability'];
// The company profile is a short wizard: one question group per screen
const WIZ: { title: string; line: string; dims: string[] }[] = [
  { title: 'Your business', line: 'Type what your company does, or browse the sectors below and press “Make main”.', dims: [] },
  { title: 'Size and model', line: 'How big you are and how you make money.', dims: ['company_size', 'business_model', 'customer_type', 'market_served'] },
  { title: 'Reach and structure', line: 'Where you operate, who owns you and what stage you are at.', dims: ['geo_scope', 'ownership', 'legal_structure', 'maturity', 'capability'] },
  { title: 'Niches and review', line: 'Add your specialisations, check everything, then save.', dims: [] }
];

function IndustriesApp() {
  const account = useAccount();
  const canChange = !!account?.isManager;
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [search, setSearch] = useState('');
  const [sector, setSector] = useState('');
  const [open, setOpen] = useState<string>('');
  const [primary, setPrimary] = useState<string | null>(null);
  const [secondary, setSecondary] = useState<string[]>([]);
  const [specs, setSpecs] = useState('');
  const [dims, setDims] = useState<Record<string, string | string[]>>({});
  const [wiz, setWiz] = useState(0);
  const { busy, run } = useSubmit();

  const load = () => rpc<Data>('core', 'industry_taxonomy_for')
    .then((d) => {
      setData(d); setError('');
      if (d.mine) {
        setPrimary(d.mine.primary_code); setSecondary(d.mine.secondary || []);
        setSpecs((d.mine.specializations || []).join(', ')); setDims(d.mine.dims || {});
      }
    })
    .catch((err) => setError(err.message));
  useEffect(() => { load(); }, []);

  const byCode = useMemo(() => new Map((data?.nodes || []).map((n) => [n.c, n])), [data]);
  const kids = useMemo(() => {
    const m = new Map<string, Node[]>();
    (data?.nodes || []).forEach((n) => { if (n.p) m.set(n.p, [...(m.get(n.p) || []), n]); });
    return m;
  }, [data]);
  const tradesUsed = useMemo(() => new Set([primary, ...secondary].filter(Boolean) as string[]).size, [primary, secondary]);
  const tradesCapped = atPlanCap(data?.plan, tradesUsed, data?.trades_limit);
  const sectors = (data?.nodes || []).filter((n) => n.l === 1);
  const subs = (data?.nodes || []).filter((n) => n.l === 3);
  const packCount = new Set(subs.map((s) => s.k).filter(Boolean)).size;

  const path = (code: string | null) => {
    const out: Node[] = [];
    let n = code ? byCode.get(code) : undefined;
    while (n) { out.unshift(n); n = n.p ? byCode.get(n.p) : undefined; }
    return out;
  };
  const pathText = (code: string) => path(code).map((n) => n.n).join(' › ');

  const q = search.trim().toLowerCase();
  const hits = q.length >= 2
    ? subs.filter((s) => pathText(s.c).toLowerCase().includes(q) || (s.pn || '').toLowerCase().includes(q) || (s.na || '').startsWith(q) || (s.ne || '').startsWith(q) || (s.is || '').startsWith(q)).slice(0, 60)
    : [];

  const toggleSecondary = (code: string) => setSecondary((s) => {
    if (s.includes(code)) return s.filter((x) => x !== code);
    if (s.length >= 20) return s;
    if (atPlanCap(data?.plan, tradesUsed, data?.trades_limit)) return s;
    return [...s, code];
  });
  const setDim = (dim: string, code: string, multi: boolean) => setDims((d) => {
    if (!multi) return { ...d, [dim]: d[dim] === code ? '' : code };
    const cur = Array.isArray(d[dim]) ? (d[dim] as string[]) : [];
    return { ...d, [dim]: cur.includes(code) ? cur.filter((x) => x !== code) : [...cur, code] };
  });

  const save = (installPack: boolean) => run(async () => {
    try {
      const clean = Object.fromEntries(Object.entries(dims).filter(([, v]) => (Array.isArray(v) ? v.length : v)));
      const specializations = specs.split(',').map((s) => s.trim()).filter(Boolean).slice(0, 30);
      const res = await rpc<{ pack: string | null }>('core', 'set_classification', {
        p_primary: primary, p_secondary: secondary.filter((c) => c !== primary), p_specializations: specializations, p_dims: clean
      });
      if (installPack && res?.pack && primary) {
        const out = await rpc<{ template_items?: number; template_accounts?: number; practices?: number; modules_capped?: boolean; modules_skipped?: number }>('accounting', 'install_industry_template', { p_code: primary });
        const capNote = out?.modules_capped ? ` Your free plan turned on as many of this pack's modules as it allows; ${out.modules_skipped} stayed off. Upgrade for the rest, or switch them on yourself in Modules.` : '';
        toast.success(`ErpJoy is set up for ${byCode.get(primary)?.n}`, { detail: `${out?.template_items || 0} starter products, ${out?.template_accounts || 0} accounts and ${out?.practices || 0} best practices added on top of the ${byCode.get(primary)?.pn} pack. See them on Today.${capNote}` });
      } else toast.success('Company profile saved');
      await load();
    } catch (err: any) { toast.error('Couldn’t save the industry', { detail: err.message }); }
  });

  const SubRow = ({ s }: { s: Node }) => (
    <li className={styles.facts} style={{ display: 'flex', justifyContent: 'space-between', gap: 8, alignItems: 'center', padding: '4px 0' }}>
      <span>
        {q ? <span className="muted small">{path(s.c).slice(0, 2).map((n) => n.n).join(' › ')} › </span> : null}
        <Link href={`/dashboard/industries/${encodeURIComponent(s.c)}`}><strong style={{ fontWeight: primary === s.c ? 600 : 400 }}>{s.n}</strong></Link>
        {s.pn && <span className="muted small"> · runs on {s.pn}</span>}
        {s.na && <span className={styles.code} style={{ marginLeft: 8 }} title={s.x ? 'ISIC Rev. 4, NAICS 2022 and NACE Rev. 2 codes for this activity' : 'Uses its industry’s codes'}>ISIC {s.is} · NAICS {s.na} · NACE {s.ne}</span>}
      </span>
      {canChange && (
        <span className={styles.chips}>
          <button type="button" className={`small ${primary === s.c ? 'primary' : 'ghost'}`} aria-pressed={primary === s.c} onClick={() => setPrimary(primary === s.c ? null : s.c)}>{primary === s.c ? 'Main industry' : 'Make main'}</button>
          {primary !== s.c && <button type="button" className={`small ${secondary.includes(s.c) ? 'primary' : 'ghost'}`} aria-pressed={secondary.includes(s.c)} disabled={!secondary.includes(s.c) && tradesCapped} title={!secondary.includes(s.c) && tradesCapped ? 'Free plan: upgrade to add more trades' : undefined} onClick={() => toggleSecondary(s.c)}>{secondary.includes(s.c) ? 'Also in' : 'Also'}</button>}
        </span>
      )}
    </li>
  );

  const shownSectors = sector ? sectors.filter((s) => s.c === sector) : sectors;
  const mainNode = primary ? byCode.get(primary) : undefined;

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Industries</h1>
          <p className="muted">Every kind of business, from a one-person freelancer to a multinational: {sectors.length || 26} sectors, {subs.length || '1,300+'} sub-industries. Pick what your company does and ErpJoy sets itself up for it. Size, business model and customers are separate choices, so a small builder and a global contractor share an industry but not a profile.</p>
        </div>
        <Link className="button" href="/dashboard/industries/compare">Compare industries</Link>
      </div>

      {error && <ErrorNotice title="Industries didn’t load" message={error} onRetry={load} />}
      {!data && !error && <div className="stack" role="status" aria-label="Loading industries"><SkeletonStats count={3} /><div className="card"><SkeletonTable rows={6} /></div></div>}

      {data && (
        <>
          {!mainNode && (
            <div className={`card ${x.next}`} role="note">
              <h2 className="small">Next: choose your main industry</h2>
              <p className="muted small">Search for what your company does below, or open a sector. {canChange ? 'Then press “Make main” and save, and ErpJoy adds the products, accounts, screens and go-live checklist for it.' : 'Ask an owner or admin to set it.'}</p>
            </div>
          )}
          <section className="stats" aria-label="Your industry profile">
            <Stat label="Your main industry" value={<span style={{ fontSize: 'var(--text-lg, 18px)' }}>{mainNode ? mainNode.n : 'Not set'}</span>} tone={mainNode ? undefined : 'warn'}
              note={mainNode ? <Link href={`/dashboard/industries/${encodeURIComponent(mainNode.c)}`}>See its template</Link> : 'Pick one below'} />
            <Stat label="Also active in" value={secondary.length} note="Secondary industries, up to 20" />
            <Stat label="Sub-industries covered" value={subs.length.toLocaleString()} note={`Each runs on one of ${packCount} ready industry packs`} />
          </section>
          <PlanLimitNote plan={data.plan} used={tradesUsed} limit={data.trades_limit} thing="trades (main plus secondary)" />

          {canChange && (
            <div className="card">
              <div className={styles.head}>
                <div>
                  <h2>Company profile</h2>
                  <p className="muted small">{mainNode?.pn ? <>Your main industry runs on the <strong>{mainNode.pn}</strong> pack: its workflows, KPIs, roles and go-live checklist. <Link href="/dashboard/setup/packs">See installed packs</Link>.</> : 'Choose a main industry below, then save.'}</p>
                </div>
                <div className={styles.chips}>
                  <span className="muted small">Step {wiz + 1} of {WIZ.length}</span>
                  <button className="ghost" disabled={busy} onClick={() => save(false)}>Save profile</button>
                  <button className="primary" disabled={busy || !mainNode?.k} onClick={() => save(true)}>Save and set up for this industry</button>
                </div>
              </div>
              <ol className={styles.chips} aria-label="Profile steps" style={{ listStyle: 'none', padding: 0, margin: '0 0 12px' }}>
                {WIZ.map((w, i) => (
                  <li key={w.title}><button type="button" className={`small ${i === wiz ? 'primary' : 'ghost'}`} aria-current={i === wiz ? 'step' : undefined} onClick={() => setWiz(i)}>{i < wiz ? '✓' : i + 1} {w.title}</button></li>
                ))}
              </ol>
              <div className="stack">
                <div><h3 style={{ margin: 0 }}>{WIZ[wiz].title}</h3><p className="muted small" style={{ margin: '2px 0 0' }}>{WIZ[wiz].line}</p></div>
                {wiz === 0 && (
                  <>
                    <BusinessFinder value={primary} onPick={(h) => setPrimary(h.code)} />
                    <p className="small">Main industry: <strong>{mainNode ? pathText(mainNode.c) : 'not chosen yet'}</strong></p>
                  </>
                )}
                {WIZ[wiz].dims.map((dim) => {
                  const opts = data.dims.filter((d) => d.dim === dim);
                  if (!opts.length) return null;
                  const multi = opts[0].multi;
                  const val = dims[dim];
                  return (
                    <div key={dim}>
                      <div className="small" style={{ marginBottom: 4 }}><strong>{DIM_LABEL[dim] || dim}</strong>{multi && <span className="muted"> · pick any</span>}</div>
                      <div className={styles.chips} role="group" aria-label={DIM_LABEL[dim]}>
                        {opts.map((o) => {
                          const on = multi ? Array.isArray(val) && val.includes(o.code) : val === o.code;
                          return <button key={o.code} type="button" title={o.note || undefined} className={`small ${on ? 'primary' : 'ghost'}`} aria-pressed={on} onClick={() => setDim(dim, o.code, multi)}>{o.name}{o.note && dim === 'company_size' ? ` (${o.note})` : ''}</button>;
                        })}
                      </div>
                    </div>
                  );
                })}
                {wiz === 3 && (
                  <>
                    <div>
                      <label className="small" htmlFor="specs"><strong>Specialisations</strong> <span className="muted">· your niches, comma separated (for example: cosmetic dentistry, organic dates, cross-border B2B payments)</span></label>
                      <input id="specs" value={specs} onChange={(e) => setSpecs(e.target.value)} placeholder="Add your niches" />
                    </div>
                    {secondary.length > 0 && (
                      <div className={styles.chips} aria-label="Secondary industries">
                        {secondary.map((c) => <button key={c} type="button" className="small" onClick={() => toggleSecondary(c)} aria-label={`Remove ${byCode.get(c)?.n || c}`}>{byCode.get(c)?.n} <span aria-hidden="true">×</span></button>)}
                      </div>
                    )}
                    <dl className="small" style={{ display: 'grid', gridTemplateColumns: 'max-content 1fr', gap: '4px 12px', margin: 0 }}>
                      <dt className="muted">Main industry</dt><dd style={{ margin: 0 }}>{mainNode?.n || 'Not set'}</dd>
                      {DIM_ORDER.filter((d) => (Array.isArray(dims[d]) ? (dims[d] as string[]).length : dims[d])).map((d) => {
                        const codes = Array.isArray(dims[d]) ? (dims[d] as string[]) : [dims[d] as string];
                        return <Fragment key={d}><dt className="muted">{DIM_LABEL[d]}</dt><dd style={{ margin: 0 }}>{codes.map((c) => data.dims.find((o) => o.dim === d && o.code === c)?.name || c).join(', ')}</dd></Fragment>;
                      })}
                    </dl>
                  </>
                )}
                <div className={styles.chips}>
                  {wiz > 0 && <button type="button" className="ghost" onClick={() => setWiz(wiz - 1)}>Back</button>}
                  {wiz < WIZ.length - 1 && <button type="button" className="primary" onClick={() => setWiz(wiz + 1)}>Continue</button>}
                </div>
              </div>
            </div>
          )}

          <div className={styles.filters}>
            <label className="sr-only" htmlFor="ind-search">Find an industry</label>
            <input id="ind-search" type="search" placeholder="Find your business or code: dates farm, HVAC, sukuk, 6201, 541511, 62.01…" value={search} onChange={(e) => setSearch(e.target.value)} />
            <label className="field" style={{ minWidth: 0 }}>Sector
              <select value={sector} onChange={(e) => setSector(e.target.value)} disabled={q.length >= 2} style={{ minHeight: 44 }}>
                <option value="">All {sectors.length} sectors</option>
                {sectors.map((s) => <option key={s.c} value={s.c}>{s.i ? `${s.i} · ` : ''}{s.n} ({(kids.get(s.c) || []).reduce((n, g) => n + (kids.get(g.c) || []).length, 0)})</option>)}
              </select>
            </label>
          </div>

          {q.length >= 2 ? (
            <div className="card">
              <p className="muted small" role="status" aria-live="polite">{hits.length === 60 ? 'Showing the first 60 matches. Add a word to narrow it down.' : `${hits.length} ${hits.length === 1 ? 'match' : 'matches'}`}</p>
              {hits.length === 0
                ? <EmptyState icon="governance" title="No industry matches" line="Try a broader word, like clinic, farm, software or shop. Then add your niche as a specialisation." action={{ label: 'Clear search', onClick: () => setSearch('') }} />
                : <ul style={{ listStyle: 'none', margin: 0, padding: 0 }}>{hits.map((s) => <SubRow key={s.c} s={s} />)}</ul>}
            </div>
          ) : (
            <div className={styles.grid}>
              {shownSectors.map((s) => (
                <article key={s.c} className={`card ${styles.pack}`}>
                  <div className={styles.packHead}>
                    <strong>{s.n}</strong>
                    {s.i && <span className={styles.code} title="ISIC Rev. 4 section">ISIC {s.i}</span>}
                  </div>
                  <span className="muted small">{(kids.get(s.c) || []).reduce((n, g) => n + (kids.get(g.c) || []).length, 0)} sub-industries</span>
                  {(kids.get(s.c) || []).map((g) => (
                    <div key={g.c}>
                      <button type="button" className="ghost small" aria-expanded={open === g.c} onClick={() => setOpen(open === g.c ? '' : g.c)} style={{ width: '100%', justifyContent: 'space-between', display: 'flex' }}>
                        <span>{g.n} {g.na && <span className={styles.code}>ISIC {g.is} · NAICS {g.na} · NACE {g.ne}</span>}</span><span className="muted">{(kids.get(g.c) || []).length} <span aria-hidden="true">{open === g.c ? '−' : '+'}</span></span>
                      </button>
                      {open === g.c && <ul style={{ listStyle: 'none', margin: '4px 0 8px', padding: 0 }}>{(kids.get(g.c) || []).map((x) => <SubRow key={x.c} s={x} />)}</ul>}
                    </div>
                  ))}
                </article>
              ))}
            </div>
          )}
          {!canChange && <p className="muted small">Only owners and admins can change the company’s industry.</p>}
          <p className="muted small">Sector letters are UN ISIC Rev. 4 sections. Every industry and sub-industry carries its ISIC Rev. 4 class (worldwide), NAICS 2022 (North America) and NACE Rev. 2 (European Union) code, the closest standard class for that activity. Check the official code with your statistics office or registrar before you file.</p>
        </>
      )}
    </div>
  );
}
