import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import Link from 'next/link';
import AppShell, { useAccount } from '@/components/AppShell';
import { act, copyText, Field, origin, Table, Tabs, useRpc } from '@/components/IndustryTools';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import ProjectsNav from '@/components/ProjectsNav';
import ps from '@/styles/projects.module.css';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, money, today } from '@/lib/api';
import { parseCsv } from '@/lib/csv';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Media: royalty terms and automatic sales, statements by email and the author page, production costs into the books,
// rights availability, ad traffic and make-goods, and residuals.
export default function MediaMore() {
  return <AppShell><MediaTools /></AppShell>;
}

type Tab = 'royalties' | 'statements' | 'costs' | 'rights' | 'traffic' | 'residuals';
const TABS: [Tab, string][] = [['royalties', 'Royalty terms'], ['statements', 'Statements'], ['costs', 'Costs to the books'],
  ['rights', 'Rights search'], ['traffic', 'Ad traffic'], ['residuals', 'Residuals']];
const monthStart = () => `${today().slice(0, 7)}-01`;

function MediaTools() {
  const [tab, setTabState] = useState<Tab>('royalties');
  const router = useRouter();
  useEffect(() => { const q = router.query.tab as Tab; if (TABS.some(([k]) => k === q)) setTabState(q); }, [router.query.tab]);
  const setTab = (next: Tab) => {
    setTabState(next);
    router.replace({ pathname: router.pathname, query: next === 'royalties' ? {} : { tab: next } }, undefined, { shallow: true });
  };
  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Media tools</h1>
          <p className="muted">More for publishers, labels and producers. Contracts, licences and ad bookings are set up on <Link href="/dashboard/projects/media">Media</Link>.</p>
        </div>
      </div>
      <Tabs panelId="media-more-panel" tabs={TABS} value={tab} onChange={setTab} label="Media tools" />
      <div role="tabpanel" id="media-more-panel" aria-labelledby={`media-more-panel-tab-${tab}`}>
        {tab === 'royalties' && <RoyaltyTerms />}
        {tab === 'statements' && <Statements />}
        {tab === 'costs' && <Costs />}
        {tab === 'rights' && <Rights />}
        {tab === 'traffic' && <Traffic />}
        {tab === 'residuals' && <Residuals />}
      </div>
    </div>
  );
}

// ---------- Royalty terms and automatic sales ----------
function RoyaltyTerms() {
  const data = useRpc('projects', 'media_royalty_extras');
  const [editing, setEditing] = useState<any>(null);
  const [range, setRange] = useState({ from: monthStart(), to: today() });
  const { busy, run } = useSubmit();
  const pull = () => run(async () => {
    const r: any = await act('projects', 'media_royalty_pull', { p_from: range.from, p_to: range.to });
    if (r) toast.success(`Added ${r.shop_lines} shop sale${r.shop_lines === 1 ? '' : 's'} and ${r.invoice_lines} invoice line${r.invoice_lines === 1 ? '' : 's'}`);
  });
  const d: any = data.data;
  return (
    <div className="stack">
      <div className="card stack">
        <h3 style={{ margin: 0 }}>Bring in sales automatically</h3>
        <p className="muted">Link each contract to a product, or to words that appear on your invoice lines (for example the book's title). Paid shop orders (less returns) and issued invoices in the dates you choose are added to the right contract once.</p>
        <div className="form-grid">
          <Field label="From"><input type="date" value={range.from} onChange={(e) => setRange({ ...range, from: e.target.value })} /></Field>
          <Field label="To"><input type="date" value={range.to} onChange={(e) => setRange({ ...range, to: e.target.value })} /></Field>
          <div><button type="button" className="primary" disabled={busy} aria-busy={busy || undefined} onClick={pull}>{busy ? 'Bringing in…' : 'Bring in sales'}</button></div>
        </div>
      </div>
      <ErrorNotice message={data.error} onRetry={data.reload} />
      {!d ? (data.error ? null : <SkeletonTable rows={4} columns={6} />) : (
        <Table search="Search contracts" emptyAction={{ label: 'Go to Media', href: '/dashboard/projects/media?tab=royalties' }} empty="No royalty contracts yet. Add them on the Media page." rows={d.contracts} columns={[
          { label: 'Author or artist', render: (c) => <><strong>{c.payee}</strong><div className="muted small">{c.title}</div></> },
          { label: 'Sales come from', hidePhone: true, render: (c) => [c.item_name && `Product: ${c.item_name}`, c.match_text && `Lines mentioning "${c.match_text}"`].filter(Boolean).join(' · ') || <span className="muted">Entered by hand</span> },
          { label: 'Rate steps', hidePhone: true, render: (c) => (c.tiers ? c.tiers.map((t: any) => `${t.rate_pct}% from ${t.from_units}`).join(', ') : 'One rate') },
          { label: 'Held for returns', hidePhone: true, render: (c) => (Number(c.reserve_pct) > 0 ? `${c.reserve_pct}% for ${c.reserve_release_months} months` : 'None') },
          { label: 'Reserve held now', render: (c) => money(c.reserve_open), right: true },
          { label: 'Paid in', hidePhone: true, render: (c) => c.currency || d.base_currency },
          { label: '', render: (c) => <button onClick={() => setEditing({ ...c, tiers: c.tiers || [] })}>Terms</button> }
        ]} />
      )}
      {editing && <TermsForm contract={editing} items={d?.items || []} base={d?.base_currency} onClose={() => setEditing(null)} onDone={() => { setEditing(null); data.reload(); }} />}
    </div>
  );
}

function TermsForm({ contract, items, base, onClose, onDone }: { contract: any; items: any[]; base: string; onClose: () => void; onDone: () => void }) {
  const [f, setF] = useState<any>({ item_id: contract.item_id || '', match_text: contract.match_text || '', currency: contract.currency || '',
    reserve_pct: contract.reserve_pct, reserve_release_months: contract.reserve_release_months, tiers: contract.tiers });
  const { busy, run } = useSubmit();
  const setTier = (i: number, k: string, v: any) => setF({ ...f, tiers: f.tiers.map((t: any, j: number) => (j === i ? { ...t, [k]: v } : t)) });
  const save = (e: FormEvent) => run(async () => {
    e.preventDefault();
    if (await act('projects', 'media_royalty_terms_save', { p_contract: contract.id, p_data: { ...f, tiers: f.tiers.length ? f.tiers : null } }, 'Terms saved') !== undefined) onDone();
  });
  return (
    <Modal title={`Terms for ${contract.payee}`} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <Field label="Product sold in your shop or on invoices"><select value={f.item_id} onChange={(e) => setF({ ...f, item_id: e.target.value })}><option value="">None</option>{items.map((i) => <option key={i.id} value={i.id}>{i.name}</option>)}</select></Field>
        <Field label="Or invoice and shop lines that mention"><input value={f.match_text} onChange={(e) => setF({ ...f, match_text: e.target.value })} placeholder="The title as it appears on your lines" /></Field>
        <h4>Rate steps (leave empty to use the contract's single rate)</h4>
        {f.tiers.map((t: any, i: number) => (
          <div className="form-grid" key={i}>
            <Field label="From copies sold (lifetime)"><input type="number" min={0} value={t.from_units} onChange={(e) => setTier(i, 'from_units', e.target.value)} /></Field>
            <Field label="Rate (%)"><input type="number" min={0} max={100} step="0.01" value={t.rate_pct} onChange={(e) => setTier(i, 'rate_pct', e.target.value)} /></Field>
            <div><button type="button" onClick={() => setF({ ...f, tiers: f.tiers.filter((_: any, j: number) => j !== i) })}>Remove</button></div>
          </div>
        ))}
        <div><button type="button" onClick={() => setF({ ...f, tiers: [...f.tiers, { from_units: f.tiers.length ? '' : 0, rate_pct: '' }] })}>Add a rate step</button></div>
        <Field label="Hold back against returns (% of royalties earned)"><input type="number" min={0} max={100} step="0.01" value={f.reserve_pct} onChange={(e) => setF({ ...f, reserve_pct: e.target.value })} /></Field>
        <Field label="Release the held amount after (months)"><input type="number" min={0} value={f.reserve_release_months} onChange={(e) => setF({ ...f, reserve_release_months: e.target.value })} /></Field>
        <Field label={`Statement currency (blank: ${base})`}><input value={f.currency} maxLength={3} onChange={(e) => setF({ ...f, currency: e.target.value.toUpperCase() })} placeholder="USD" /></Field>
        <div className="actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Savingâ€¦' : 'Save'}</button></div>
      </form>
    </Modal>
  );
}

// ---------- Statements: email and author page ----------
function Statements() {
  const base = useRpc('projects', 'media_royalties');
  const extra = useRpc('projects', 'media_royalty_extras');
  const { busy, run } = useSubmit();
  const extraOf = (id: string) => (extra.data?.statements || []).find((s: any) => s.id === id) || {};
  const contractOf = (title: string, payee: string) => (extra.data?.contracts || []).find((c: any) => c.title === title && c.payee === payee);
  const portal = (contractId: string, fresh = false) => run(async () => {
    const tok = await act<string>('projects', 'media_royalty_portal_link', { p_contract: contractId, p_new: fresh });
    if (tok) { await copyText(`${origin()}/royalties/${tok}`, 'Author page link'); extra.reload(); }
  });
  const email = (s: any) => run(async () => {
    const c = contractOf(s.title, s.payee);
    if (!c) return;
    const tok = await act<string>('projects', 'media_royalty_portal_link', { p_contract: c.id, p_new: false });
    if (!tok) return;
    const msg: any = await act('projects', 'media_statement_email', { p_statement: s.id, p_portal_url: `${origin()}/royalties/${tok}` });
    if (!msg) return;
    if (!(await confirmDialog(`Send the statement to ${msg.to}?`))) return;
    try {
      await api.post('/api/crm/emails', { contact_id: msg.contact_id, subject: msg.subject, body: msg.body });
      await act('projects', 'media_statement_emailed', { p_statement: s.id }, `Statement sent to ${msg.to}`);
      extra.reload();
    } catch (err: any) { toast.error(err.message); }
  });
  const d: any = base.data;
  const unsent = (d?.statements || []).filter((s: any) => !extraOf(s.id).emailed_at);
  return (
    <div className="stack">
      <ErrorNotice message={base.error || extra.error} onRetry={() => { base.reload(); extra.reload(); }} />
      {d && extra.data && d.statements.length > 0 && (
        unsent.length
          ? <p className={ps.callout} role="status"><b>{unsent.length} of {d.statements.length} statement{d.statements.length === 1 ? ' has' : 's have'} not been emailed.</b> Use “Email” on each so authors see what they earned.</p>
          : <p className={`${ps.callout} ${ps.calloutGood}`} role="status">Every statement has been emailed.</p>
      )}
      <p className="muted">Post statements on the <Link href="/dashboard/projects/media?tab=royalties">Media royalties</Link> tab. Here you can email each one and give authors their own page with every statement and recent sales.</p>
      {!d || !extra.data ? ((base.error || extra.error) ? null : <SkeletonTable rows={4} columns={7} />) : (
        <>
          <Table search="Search statements" emptyAction={{ label: 'Post statements on Media', href: '/dashboard/projects/media?tab=royalties' }} empty="No statements yet." rows={d.statements} columns={[
            { label: 'Author', render: (s) => <><strong>{s.payee}</strong><div className="muted small">{s.title}</div></> },
            { label: 'Period', hidePhone: true, render: (s) => `${formatDate(s.period_start)} to ${formatDate(s.period_end)}` },
            { label: 'Earned', hidePhone: true, render: (s) => money(s.earned), right: true },
            { label: 'Held / released', hidePhone: true, render: (s) => `${money(extraOf(s.id).reserve_held)} / ${money(extraOf(s.id).reserve_released)}`, right: true },
            { label: 'Due', render: (s) => <>{money(s.payable)}{extraOf(s.id).currency && extraOf(s.id).currency !== extra.data.base_currency && <div className="muted small">{extraOf(s.id).currency} {extraOf(s.id).payable_fx}</div>}</>, right: true },
            { label: 'Emailed', hidePhone: true, render: (s) => (extraOf(s.id).emailed_at ? formatDate(extraOf(s.id).emailed_at) : '–') },
            { label: '', render: (s) => <button type="button" disabled={busy} onClick={() => email(s)} aria-label={`Email statement to ${s.payee}`}>Email</button> }
          ]} />
          <h3>Author pages</h3>
          <Table search="Search contracts" empty="No contracts." rows={extra.data.contracts} columns={[
            { label: 'Author', render: (c) => `${c.payee} · ${c.title}` },
            { label: 'Page', render: (c) => (c.has_portal ? 'Shared' : 'Not shared yet') },
            { label: '', render: (c) => <><button type="button" disabled={busy} onClick={() => portal(c.id)} aria-label={`Copy author page link for ${c.payee}`}>Copy link</button> {c.has_portal && <button type="button" disabled={busy} aria-label={`Make a new author page link for ${c.payee}`} onClick={async () => (await confirmDialog('Make a new link? The old one stops working.')) && portal(c.id, true)}>New link</button>}</> }
          ]} />
        </>
      )}
    </div>
  );
}

// ---------- Production costs into the books ----------
function Costs() {
  const isManager = !!useAccount()?.isManager;
  const data = useRpc('projects', 'media_cost_postings');
  const [posting, setPosting] = useState<any>(null);
  const { busy, run } = useSubmit();
  const d: any = data.data;
  const post = (e: FormEvent) => run(async () => {
    e.preventDefault();
    if (await act('projects', 'media_cost_post', { p_cost: posting.id, p_expense: posting.expense, p_credit: posting.credit }, 'Cost is in the books')) { setPosting(null); data.reload(); }
  });
  return (
    <div className="stack">
      <p className="muted">Costs added against a production's budget can go straight into the books: choose the cost account and where it was paid from (or the supplier account it is owed on).</p>
      <ErrorNotice message={data.error} onRetry={data.reload} />
      {d && (d.costs || []).some((c: any) => !c.entry_id) && (
        <p className={ps.callout} role="status"><b>{d.costs.filter((c: any) => !c.entry_id).length} cost{d.costs.filter((c: any) => !c.entry_id).length === 1 ? ' is' : 's are'} not in the books yet</b> ({money(d.costs.filter((c: any) => !c.entry_id).reduce((s: number, c: any) => s + Number(c.amount || 0), 0))}).</p>
      )}
      {!d ? (data.error ? null : <SkeletonTable rows={4} columns={6} />) : (
        <Table search="Search costs" empty="No production costs yet." rows={d.costs} columns={[
          { label: 'Production', render: (c) => <><strong>{c.project}</strong><div className="muted small">{c.department}</div></> },
          { label: 'Date', hidePhone: true, render: (c) => formatDate(c.cost_date) },
          { label: 'Supplier', hidePhone: true, render: (c) => c.supplier || '' },
          { label: 'Amount', render: (c) => money(c.amount), right: true },
          { label: 'In the books', render: (c) => (c.entry_id ? <span className="badge success">Journal {c.entry_number}</span> : 'Not yet') },
          { label: '', render: (c) => !c.entry_id && isManager && <button type="button" aria-label={`Put ${c.project} ${money(c.amount)} in the books`} onClick={() => setPosting({ ...c, expense: d.expense_accounts[0]?.id || '', credit: d.credit_accounts[0]?.id || '' })}>Put in the books</button> }
        ]} />
      )}
      {posting && (
        <Modal title={`${posting.project}: ${money(posting.amount)}`} onClose={() => setPosting(null)}>
          <form className="stack" onSubmit={post}>
            <Field label="Cost account"><select value={posting.expense} onChange={(e) => setPosting({ ...posting, expense: e.target.value })}>{d.expense_accounts.map((a: any) => <option key={a.id} value={a.id}>{a.name}</option>)}</select></Field>
            <Field label="Paid from, or owed on"><select value={posting.credit} onChange={(e) => setPosting({ ...posting, credit: e.target.value })}>{d.credit_accounts.map((a: any) => <option key={a.id} value={a.id}>{a.name}</option>)}</select></Field>
            <div className="actions"><button type="button" onClick={() => setPosting(null)}>Cancel</button><button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Posting…' : 'Post'}</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}

// ---------- Rights availability ----------
const STATE: Record<string, [string, string]> = { available: ['Available', 'success'], not_held: ['We don\'t hold these rights', 'danger'], licensed_exclusively: ['Licensed exclusively', 'danger'], held_back: ['Held back', 'warning'] };

function Rights() {
  const [q, setQ] = useState({ title: '', territory: '', media: '', from: today(), to: '' });
  const [res, setRes] = useState<any[] | null>(null);
  const [hold, setHold] = useState<any>(null);
  const rights = useRpc<any[]>('projects', 'media_rights_list');
  const { busy, run } = useSubmit();
  const search = (e?: FormEvent) => run(async () => {
    e?.preventDefault();
    const r = await act<any[]>('projects', 'media_rights_availability', { p_title: q.title || null, p_territory: q.territory || null, p_media: q.media || null, p_from: q.from, p_to: q.to || null });
    if (r) setRes(r);
  });
  const saveHold = (e: FormEvent) => run(async () => {
    e.preventDefault();
    if (await act('projects', 'media_right_holdback', { p_id: hold.id, p_media: hold.holdback_media, p_territory: hold.holdback_territory, p_until: hold.holdback_until || null }, 'Holdback saved') !== undefined) { setHold(null); rights.reload(); }
  });
  return (
    <div className="stack">
      <form className="card form-grid" onSubmit={search}>
        <Field label="Title (blank: all)"><input value={q.title} onChange={(e) => setQ({ ...q, title: e.target.value })} /></Field>
        <Field label="Territory"><input value={q.territory} placeholder="Worldwide" onChange={(e) => setQ({ ...q, territory: e.target.value })} /></Field>
        <Field label="Media"><input value={q.media} placeholder="TV, Streaming, Print" onChange={(e) => setQ({ ...q, media: e.target.value })} /></Field>
        <Field label="From"><input type="date" value={q.from} onChange={(e) => setQ({ ...q, from: e.target.value })} required /></Field>
        <Field label="To (blank: open-ended)"><input type="date" value={q.to} onChange={(e) => setQ({ ...q, to: e.target.value })} /></Field>
        <div><button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Checking…' : 'Check availability'}</button></div>
      </form>
      {res && <p className="sr-only" aria-live="polite">{res.length} title{res.length === 1 ? '' : 's'} checked</p>}
      {res && (
        <Table search="Search titles" empty="No titles match." rows={res} columns={[
          { label: 'Title', render: (r) => <strong>{r.title}</strong> },
          { label: 'Can we license it?', render: (r) => <span className={`badge ${STATE[r.status][1]}`}>{STATE[r.status][0]}</span> },
          { label: 'Our rights from', hidePhone: true, render: (r) => r.held_by.map((h: any) => `${h.party} (${h.territory}${h.media ? `, ${h.media}` : ''})`).join('; ') || '–' },
          { label: 'Blocked by', hidePhone: true, render: (r) => [...r.exclusive_licences.map((x: any) => `${x.party} exclusive to ${formatDate(x.ends_on) || 'open-ended'}`), ...r.holdbacks.map((x: any) => `${x.party} holdback to ${formatDate(x.holdback_until)}`)].join('; ') || '–' }
        ]} />
      )}
      <h3>Holdbacks on licences you sold</h3>
      <p className="muted">A holdback stops you selling other media or territories until a date, for example no streaming until six months after the TV window.</p>
      <ErrorNotice message={rights.error} onRetry={rights.reload} />
      {!rights.data ? (rights.error ? null : <SkeletonTable rows={3} columns={4} />) : (
        <Table search="Search licences" empty="No licences sold yet." rows={rights.data.filter((r: any) => r.direction === 'out')} columns={[
          { label: 'Licence', render: (r) => `${r.title} to ${r.party} (${r.territory}${r.media ? `, ${r.media}` : ''})` },
          { label: 'Holdback', render: (r) => (r.holdback_until ? `${r.holdback_media || 'All media'} in ${r.holdback_territory || 'all territories'} until ${formatDate(r.holdback_until)}` : 'None') },
          { label: '', render: (r) => <button type="button" onClick={() => setHold({ ...r })} aria-label={`Set holdback on ${r.title} to ${r.party}`}>Set holdback</button> }
        ]} />
      )}
      {hold && (
        <Modal title={`Holdback for ${hold.title}`} onClose={() => setHold(null)}>
          <form className="stack" onSubmit={saveHold}>
            <Field label="Media held back (blank: all)"><input value={hold.holdback_media || ''} onChange={(e) => setHold({ ...hold, holdback_media: e.target.value })} /></Field>
            <Field label="Territory (blank: all)"><input value={hold.holdback_territory || ''} onChange={(e) => setHold({ ...hold, holdback_territory: e.target.value })} /></Field>
            <Field label="Until (blank removes the holdback)"><input type="date" value={hold.holdback_until || ''} onChange={(e) => setHold({ ...hold, holdback_until: e.target.value })} /></Field>
            <div className="actions"><button type="button" onClick={() => setHold(null)}>Cancel</button><button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Savingâ€¦' : 'Save'}</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}

// ---------- Ad traffic, proof of play, make-goods, connections ----------
function Traffic() {
  const isManager = !!useAccount()?.isManager;
  const [range, setRange] = useState({ from: monthStart(), to: today() });
  const data = useRpc('projects', 'media_traffic', { p_from: range.from, p_to: range.to }, [range.from, range.to]);
  const [mg, setMg] = useState<any>(null);
  const [conn, setConn] = useState<any>(null);
  const { busy, run } = useSubmit();
  const mark = (l: any, status: string) => run(async () => {
    if (await act('projects', 'media_airings_add', { p_rows: [{ io_line_id: l.id, status, aired_at: new Date().toISOString() }] }, status === 'aired' ? 'Marked as aired' : 'Marked as missed')) data.reload();
  });
  const importCsv = (file: File) => run(async () => {
    const rows = parseCsv(await file.text());
    const [head, ...body] = rows;
    const keys = head.map((h) => h.trim().toLowerCase().replace(/\s+/g, '_'));
    const objs = body.map((cells) => Object.fromEntries(keys.map((k, i) => [k, cells[i]])));
    const r: any = await act('projects', 'media_airings_add', { p_rows: objs });
    if (r) { toast.success(`${r.added} airings added${r.skipped.length ? `, ${r.skipped.length} rows skipped` : ''}`); data.reload(); }
  });
  const saveMg = (e: FormEvent) => run(async () => {
    e.preventDefault();
    if (await act('projects', 'media_makegood', { p_line: mg.id, p_run_date: mg.date, p_quantity: Number(mg.qty) }, 'Make-good booked at no charge')) { setMg(null); data.reload(); }
  });
  const saveConn = (e: FormEvent) => run(async () => {
    e.preventDefault();
    if (await act('projects', 'media_ad_connection_save', { p_id: conn.id || null, p_data: conn }, 'Connection saved')) { setConn(null); data.reload(); }
  });
  const d: any = data.data;
  return (
    <div className="stack">
      <div className="card form-grid">
        <Field label="Spots from"><input type="date" value={range.from} onChange={(e) => setRange({ ...range, from: e.target.value })} /></Field>
        <Field label="To"><input type="date" value={range.to} onChange={(e) => setRange({ ...range, to: e.target.value })} /></Field>
        <Field label="Import a traffic log (CSV)"><input type="file" accept=".csv,text/csv" disabled={busy} onChange={(e) => e.target.files?.[0] && importCsv(e.target.files[0])} /></Field>
      </div>
      <p className="muted small">CSV columns: io_number, slot, run_date, status (aired or missed), aired_at, spots, impressions, proof, external_ref.</p>
      <ErrorNotice message={data.error} onRetry={data.reload} />
      {d && (d.lines || []).some((l: any) => l.missed > l.made_good) && (
        <p className={`${ps.callout} ${ps.calloutDanger}`} role="status"><b>{d.lines.filter((l: any) => l.missed > l.made_good).reduce((n: number, l: any) => n + l.missed - l.made_good, 0)} missed spots are not made good yet.</b> Use “Make good” to book replacements at no charge.</p>
      )}
      {!d ? (data.error ? null : <SkeletonTable rows={4} columns={7} />) : (
        <>
          <Table search="Search spots" empty="No booked spots in these dates." rows={d.lines} columns={[
            { label: 'Order', render: (l) => <><strong>IO-{String(l.io_number).padStart(4, '0')}</strong> {l.customer}{l.makegood_of && <span className="badge"> Make-good</span>}</> },
            { label: 'Slot', hidePhone: true, render: (l) => `${l.slot}${l.channel ? ` (${l.channel})` : ''}` },
            { label: 'Date', hidePhone: true, render: (l) => formatDate(l.run_date) },
            { label: 'Booked', hidePhone: true, render: (l) => l.booked, right: true },
            { label: 'Aired', hidePhone: true, render: (l) => l.aired, right: true },
            { label: 'Missed', render: (l) => l.missed, right: true },
            { label: 'Made good', hidePhone: true, render: (l) => l.made_good, right: true },
            { label: '', render: (l) => <><button type="button" disabled={busy} onClick={() => mark(l, 'aired')} aria-label={`Mark ${l.slot} ${formatDate(l.run_date)} aired`}>Aired</button> <button type="button" disabled={busy} onClick={() => mark(l, 'missed')} aria-label={`Mark ${l.slot} ${formatDate(l.run_date)} missed`}>Missed</button>{l.missed > l.made_good && <> <button type="button" aria-label={`Make good ${l.slot} ${formatDate(l.run_date)}`} onClick={() => setMg({ ...l, date: today(), qty: l.missed - l.made_good })}>Make good</button></>}</> }
          ]} />
          <h3>Ad server and playout connections</h3>
          <p className="muted">Your ad server or playout system can post proof of play to <code>{origin()}/api/media/traffic</code> with its key in the <code>X-Getly-Token</code> header. Each airing is added once (send an external_ref).</p>
          {isManager && <div><button type="button" onClick={() => setConn({ name: '', kind: 'broadcast', is_active: true })}>New connection</button></div>}
          <Table emptyAction={isManager ? { label: 'New connection', onClick: () => setConn({ name: '', kind: 'broadcast', is_active: true }) } : undefined} empty="No connections yet." rows={d.connections} columns={[
            { label: 'Name', render: (c) => <strong>{c.name}</strong> },
            { label: 'Kind', hidePhone: true, render: (c) => ({ ad_server: 'Ad server', broadcast: 'Playout or broadcast', other: 'Other' } as any)[c.kind] },
            { label: 'Airings received', render: (c) => c.received, right: true },
            { label: 'Last', hidePhone: true, render: (c) => (c.last_at ? formatDate(c.last_at) : 'Never') },
            { label: '', render: (c) => c.token && <><button type="button" onClick={() => copyText(c.token, 'Key')} aria-label={`Copy key for ${c.name}`}>Copy key</button> <button type="button" onClick={() => setConn({ ...c, new_token: true })} aria-label={`Make a new key for ${c.name}`}>New key</button></> }
          ]} />
        </>
      )}
      {mg && (
        <Modal title={`Make good on ${mg.slot}`} onClose={() => setMg(null)}>
          <form className="stack" onSubmit={saveMg}>
            <p className="muted">Books replacement spots on the same order at no charge.</p>
            <Field label="Date"><input type="date" value={mg.date} onChange={(e) => setMg({ ...mg, date: e.target.value })} required /></Field>
            <Field label="Spots"><input type="number" min={1} value={mg.qty} onChange={(e) => setMg({ ...mg, qty: e.target.value })} /></Field>
            <div className="actions"><button type="button" onClick={() => setMg(null)}>Cancel</button><button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Booking…' : 'Book make-good'}</button></div>
          </form>
        </Modal>
      )}
      {conn && (
        <Modal title={conn.id ? (conn.new_token ? 'Make a new key' : 'Connection') : 'New connection'} onClose={() => setConn(null)}>
          <form className="stack" onSubmit={saveConn}>
            <Field label="Name"><input value={conn.name} onChange={(e) => setConn({ ...conn, name: e.target.value })} required /></Field>
            <Field label="Kind"><select value={conn.kind} onChange={(e) => setConn({ ...conn, kind: e.target.value })}><option value="ad_server">Ad server</option><option value="broadcast">Playout or broadcast</option><option value="other">Other</option></select></Field>
            {conn.new_token && <p className="muted">Saving makes a new key. The old one stops working.</p>}
            <div className="actions"><button type="button" onClick={() => setConn(null)}>Cancel</button><button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Savingâ€¦' : 'Save'}</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}

// ---------- Residuals ----------
function Residuals() {
  const isManager = !!useAccount()?.isManager;
  const data = useRpc('projects', 'media_residuals');
  const cash = useRpc('projects', 'media_royalties');
  const [rule, setRule] = useState<any>(null);
  const [runFor, setRunFor] = useState<any>(null);
  const [preview, setPreview] = useState<any>(null);
  const [pay, setPay] = useState<any>(null);
  const { busy, run } = useSubmit();
  const d: any = data.data;
  const saveRule = (e: FormEvent) => run(async () => {
    e.preventDefault();
    if (await act('projects', 'media_residual_rule_save', { p_id: rule.id || null, p_data: rule }, 'Residual saved')) { setRule(null); data.reload(); }
  });
  const doPreview = () => run(async () => {
    const r = await act('projects', 'media_residual_preview', { p_rule: runFor.id, p_from: runFor.from, p_to: runFor.to, p_base: runFor.base === '' ? null : Number(runFor.base) });
    if (r) setPreview(r);
  });
  const doPost = () => run(async () => {
    if (await act('projects', 'media_residual_post', { p_rule: runFor.id, p_from: runFor.from, p_to: runFor.to, p_base: runFor.base === '' ? null : Number(runFor.base) }, 'Residual owed is in the books')) { setRunFor(null); setPreview(null); data.reload(); }
  });
  const doPay = (e: FormEvent) => run(async () => {
    e.preventDefault();
    if (await act('projects', 'media_residual_pay', { p_run: pay.id, p_account: pay.account, p_date: pay.date }, 'Payment recorded')) { setPay(null); data.reload(); }
  });
  return (
    <div className="stack">
      <p className="muted">Residuals pay guilds and unions a share of what a production earns later. Work them out from licence fees invoiced for the production, or from a figure you enter.</p>
      <ErrorNotice message={data.error} onRetry={data.reload} />
      {d && (d.runs || []).some((x: any) => !x.paid_at) && (
        <p className={ps.callout} role="status"><b>{money(d.runs.filter((x: any) => !x.paid_at).reduce((s: number, x: any) => s + Number(x.amount || 0), 0))} in residuals is owed and not paid</b> across {d.runs.filter((x: any) => !x.paid_at).length} period{d.runs.filter((x: any) => !x.paid_at).length === 1 ? '' : 's'}.</p>
      )}
      {isManager && <div><button type="button" className="primary" onClick={() => setRule({ project_id: d?.projects[0]?.id || '', guild: '', payee: '', pct: '', basis: 'licence_fees' })}>New residual</button></div>}
      {!d ? (data.error ? null : <SkeletonTable rows={3} columns={6} />) : (
        <>
          <Table search="Search residuals" emptyAction={isManager ? { label: 'New residual', onClick: () => setRule({ project_id: d?.projects[0]?.id || '', guild: '', payee: '', pct: '', basis: 'licence_fees' }) } : undefined} empty="No residuals set up." rows={d.rules} columns={[
            { label: 'Production', render: (r) => <strong>{r.project}</strong> },
            { label: 'Guild or union', hidePhone: true, render: (r) => `${r.guild} · ${r.payee}` },
            { label: 'Share', hidePhone: true, render: (r) => `${r.pct}% of ${r.basis === 'manual' ? 'receipts you enter' : 'licence fees'}` },
            { label: 'Owed', render: (r) => money(r.owed), right: true },
            { label: 'Paid', hidePhone: true, render: (r) => money(r.paid), right: true },
            { label: '', render: (r) => isManager && <><button type="button" aria-label={`Work out ${r.guild} for ${r.project}`} onClick={() => { setPreview(null); setRunFor({ ...r, from: r.last_period_end || monthStart(), to: today(), base: '' }); }}>Work out</button> <button type="button" aria-label={`Edit ${r.guild} for ${r.project}`} onClick={() => setRule(r)}>Edit</button></> }
          ]} />
          <h3>Worked out</h3>
          <Table search="Search residual runs" empty="Nothing worked out yet." rows={d.runs} columns={[
            { label: 'Residual', render: (x) => `${x.project}: ${x.guild}` },
            { label: 'Period', hidePhone: true, render: (x) => `${formatDate(x.period_start)} to ${formatDate(x.period_end)}` },
            { label: 'Based on', hidePhone: true, render: (x) => money(x.base_amount), right: true },
            { label: 'Amount', render: (x) => money(x.amount), right: true },
            { label: 'Paid', render: (x) => (x.paid_at ? formatDate(x.paid_at) : isManager ? <button type="button" aria-label={`Pay ${x.guild} ${money(x.amount)}`} onClick={() => setPay({ ...x, account: cash.data?.cash_accounts?.[0]?.id || '', date: today() })}>Pay</button> : 'Not yet') }
          ]} />
        </>
      )}
      {rule && (
        <Modal title="Residual" onClose={() => setRule(null)}>
          <form className="stack" onSubmit={saveRule}>
            <Field label="Production"><select value={rule.project_id} onChange={(e) => setRule({ ...rule, project_id: e.target.value })}>{(d?.projects || []).map((p: any) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></Field>
            <Field label="Guild or union"><input value={rule.guild} onChange={(e) => setRule({ ...rule, guild: e.target.value })} required /></Field>
            <Field label="Paid to"><input value={rule.payee} onChange={(e) => setRule({ ...rule, payee: e.target.value })} required /></Field>
            <Field label="Share (%)"><input type="number" step="0.001" min={0} max={100} value={rule.pct} onChange={(e) => setRule({ ...rule, pct: e.target.value })} required /></Field>
            <Field label="Based on"><select value={rule.basis} onChange={(e) => setRule({ ...rule, basis: e.target.value })}><option value="licence_fees">Licence fees invoiced for the production</option><option value="manual">A figure I enter each time</option></select></Field>
            <div className="actions"><button type="button" onClick={() => setRule(null)}>Cancel</button><button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Savingâ€¦' : 'Save'}</button></div>
          </form>
        </Modal>
      )}
      {runFor && (
        <Modal title={`Work out ${runFor.guild}`} onClose={() => setRunFor(null)}>
          <div className="stack">
            <Field label="From"><input type="date" value={runFor.from} onChange={(e) => { setPreview(null); setRunFor({ ...runFor, from: e.target.value }); }} /></Field>
            <Field label="To"><input type="date" value={runFor.to} onChange={(e) => { setPreview(null); setRunFor({ ...runFor, to: e.target.value }); }} /></Field>
            {runFor.basis === 'manual' && <Field label="Receipts for the period"><input type="number" step="0.01" value={runFor.base} onChange={(e) => { setPreview(null); setRunFor({ ...runFor, base: e.target.value }); }} /></Field>}
            {preview && <p aria-live="polite">Based on {money(preview.base_amount)}: <strong>{money(preview.amount)}</strong> owed.</p>}
            <div className="actions"><button type="button" onClick={doPreview} disabled={busy}>Preview</button><button type="button" className="primary" disabled={busy || !preview} aria-busy={busy || undefined} onClick={async () => { if ((await confirmDialog(`Put ${money(preview?.amount)} owed to ${runFor.payee} in the books?`))) doPost(); }}>{busy ? 'Posting…' : 'Put in the books'}</button></div>
          </div>
        </Modal>
      )}
      {pay && (
        <Modal title={`Pay ${money(pay.amount)}`} onClose={() => setPay(null)}>
          <form className="stack" onSubmit={doPay}>
            <Field label="Paid from"><select value={pay.account} onChange={(e) => setPay({ ...pay, account: e.target.value })}>{(cash.data?.cash_accounts || []).map((a: any) => <option key={a.id} value={a.id}>{a.name}</option>)}</select></Field>
            <Field label="Date"><input type="date" value={pay.date} onChange={(e) => setPay({ ...pay, date: e.target.value })} /></Field>
            <div className="actions"><button type="button" onClick={() => setPay(null)}>Cancel</button><button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Record payment'}</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}
