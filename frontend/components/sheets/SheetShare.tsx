// The "Share and relate" panel of a spreadsheet: who in the company can use it, which customers see it in the portal,
// which records it belongs to, and embed codes for web pages. Every change is saved at once.
import { ReactNode, useCallback, useEffect, useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import Drawer from '@/components/Drawer';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { embedCode, LINK_KINDS, type LinkKind } from '@/lib/sheets';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/sheets.module.css';

type Access = 'none' | 'view' | 'edit';
type Found = { id: string; label: string; portal?: boolean };
type Panel = {
  can_share: boolean; company_access: Access; embeds_allowed: boolean; owner: string | null;
  people: { id: string; name: string; role: string; access: Access }[];
  clients: Found[]; embeds: { id: string; at: string; by: string | null }[]; links: { kind: LinkKind; id: string; label: string }[];
};
const ACCESS: { value: Access; label: string }[] = [{ value: 'none', label: 'No access' }, { value: 'view', label: 'Can view' }, { value: 'edit', label: 'Can edit' }];
const kindName = (kind: string) => LINK_KINDS.find((k) => k.kind === kind)?.label || kind;

// Types to search, picks one. Shows the latest matches before anything is typed
function Picker({ label, search, onPick, busy }: { label: string; search: (q: string) => Promise<Found[]>; onPick: (item: Found) => void; busy: boolean }) {
  const [q, setQ] = useState('');
  const [found, setFound] = useState<Found[] | null>(null);
  const [open, setOpen] = useState(false);
  useEffect(() => {
    if (!open) return;
    let live = true;
    const timer = setTimeout(() => search(q).then((list) => { if (live) setFound(list); }, (err) => { if (live) { setFound([]); toast.error('That search didn’t work', { detail: err.message }); } }), q ? 250 : 0);
    return () => { live = false; clearTimeout(timer); };
  }, [q, open, search]);
  return (
    <>
      <input type="search" aria-label={label} placeholder={label} value={q} onFocus={() => setOpen(true)} onChange={(e) => { setQ(e.target.value); setOpen(true); }} />
      {open && found && (
        <div className={s.found}>
          {found.length === 0 && <p className="muted small" style={{ padding: 8 }}>Nothing found.</p>}
          {found.map((x) => <button key={x.id} type="button" disabled={busy} onClick={() => { onPick(x); setOpen(false); setQ(''); }}>{x.label}{x.portal === false && <span className="muted small"> · no portal sign-in yet</span>}</button>)}
        </div>
      )}
    </>
  );
}

const Section = ({ title, line, children }: { title: string; line?: string; children: ReactNode }) => (
  <section className={s.section}><h3>{title}</h3>{line && <p className="muted small">{line}</p>}{children}</section>
);

export default function SheetShare({ id, name, canEdit, open, onClose }: { id: string; name: string; canEdit: boolean; open: boolean; onClose: () => void }) {
  const [panel, setPanel] = useState<Panel | null>(null);
  const [error, setError] = useState('');
  const [kind, setKind] = useState<LinkKind>('project');
  const [code, setCode] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setPanel(await rpc<Panel>('docs', 'sheet_panel', { p_sheet: id })); setError(''); } catch (err: any) { setError(err.message); }
  }, [id]);
  useEffect(() => { if (open) { setCode(''); load(); } }, [open, load]);

  const change = (fn: string, args: Record<string, unknown>, done?: string) => run(async () => {
    try { await rpc('docs', fn, { p_sheet: id, ...args }); if (done) toast.success(done); } catch (err: any) { toast.error('That didn’t save', { detail: err.message }); }
    await load();
  });
  const makeCode = async () => {
    if (!(await confirmDialog('Show this spreadsheet on a web page?', { detail: 'Anyone who opens the page can read the values in it. Formulas, notes, highlight rules and hidden rows, columns and sheets are left out.', confirmLabel: 'Make embed code' }))) return;
    run(async () => {
      try { setCode(embedCode(window.location.origin, await rpc<string>('docs', 'sheet_embed_create', { p_sheet: id }), name)); } catch (err: any) { toast.error('No embed code was made', { detail: err.message }); }
      await load();
    });
  };
  const stop = async (embed: string) => {
    if (await confirmDialog('Stop this embed code?', { detail: 'Web pages that use it will stop showing the spreadsheet.', confirmLabel: 'Stop it' })) change('sheet_embed_stop', { p_embed: embed }, 'Embed code stopped');
  };
  const copy = () => navigator.clipboard?.writeText(code).then(() => toast.success('Copied'), () => toast.error('Your browser didn’t allow copying', { detail: 'Select the code and copy it yourself.' }));
  const searchRecords = useCallback((q: string) => rpc<Found[]>('docs', 'sheet_record_search', { p_kind: kind, p_query: q }), [kind]);
  const searchCustomers = useCallback((q: string) => rpc<Found[]>('docs', 'sheet_customer_search', { p_query: q }), []);

  return (
    <Drawer open={open} title="Share and relate" subtitle={name} onClose={onClose}>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {!panel ? !error && <SkeletonText lines={8} /> : (
        <>
          <Section title="People" line={panel.can_share ? 'Someone you add is told straight away. Company owners and admins can always open it.' : `Shared by ${panel.owner || 'its owner'}. Only they or an admin can change who has access.`}>
            {panel.can_share && (
              <label className={s.line}><span>Everyone in the company</span>
                <select value={panel.company_access} disabled={busy} onChange={(e) => change('sheet_company_access', { p_access: e.target.value })}>{ACCESS.map((a) => <option key={a.value} value={a.value}>{a.label}</option>)}</select>
              </label>
            )}
            {panel.people.map((person) => (
              <label key={person.id} className={s.line}><span>{person.name}</span>
                {['owner', 'admin'].includes(person.role) ? <span className="muted small" style={{ flex: 'none' }}>{person.role === 'owner' ? 'Company owner' : 'Admin'}</span>
                  : panel.can_share
                    ? <select value={person.role === 'viewer' && person.access === 'edit' ? 'view' : person.access} disabled={busy} onChange={(e) => change('sheet_share', { p_user: person.id, p_access: e.target.value })}>
                        {ACCESS.filter((a) => person.role !== 'viewer' || a.value !== 'edit').map((a) => <option key={a.value} value={a.value}>{a.label}</option>)}
                      </select>
                    : <span className="muted small" style={{ flex: 'none' }}>{ACCESS.find((a) => a.value === person.access)?.label}</span>}
              </label>
            ))}
          </Section>

          <Section title="Related records" line="The spreadsheet also shows on the page of each record it belongs to.">
            {panel.links.length === 0 && <p className="muted small">Not related to anything yet.</p>}
            {panel.links.map((link) => (
              <div key={`${link.kind}${link.id}`} className={s.line}><span>{link.label}</span>
                {canEdit && <button type="button" className="small ghost" disabled={busy} aria-label={`Remove ${link.label}`} onClick={() => change('sheet_link', { p_kind: link.kind, p_record: link.id, p_on: false })}>Remove</button>}
              </div>
            ))}
            {canEdit && (
              <>
                <label className={s.line}><span>Type of record</span>
                  <select value={kind} onChange={(e) => setKind(e.target.value as LinkKind)}>{LINK_KINDS.map((k) => <option key={k.kind} value={k.kind}>{k.label}</option>)}</select>
                </label>
                <Picker key={kind} label={`Find a ${kindName(kind).toLowerCase()}`} search={searchRecords} busy={busy} onPick={(x) => change('sheet_link', { p_kind: kind, p_record: x.id, p_on: true })} />
              </>
            )}
          </Section>

          {panel.can_share && (
            <>
              <Section title="Customers" line="They see it in the client portal. They can’t change it, and formulas, notes, highlight rules and hidden parts are left out.">
                {panel.clients.map((c) => (
                  <div key={c.id} className={s.line}><span>{c.label}</span><button type="button" className="small ghost" disabled={busy} aria-label={`Stop sharing with ${c.label}`} onClick={() => change('sheet_client', { p_customer: c.id, p_on: false })}>Remove</button></div>
                ))}
                <Picker label="Find a customer" search={searchCustomers} busy={busy} onPick={(x) => change('sheet_client', { p_customer: x.id, p_on: true }, `Shared with ${x.label}`)} />
              </Section>
              <Section title="Show on a web page" line={panel.embeds_allowed ? 'An embed code shows the live spreadsheet on any page. It can be read but not changed.' : 'Your company has switched this off.'}>
                {code && (
                  <div role="status" className="stack"><strong>Copy this code now. It will not be shown again.</strong>
                    <textarea readOnly rows={4} className={s.code} aria-label="Embed code" value={code} onFocus={(e) => e.target.select()} />
                    <div><button type="button" className="primary" onClick={copy}>Copy code</button></div>
                  </div>
                )}
                {panel.embeds.map((e) => (
                  <div key={e.id} className={s.line}><span className="small">Made {new Date(e.at).toLocaleString()}{e.by ? ` by ${e.by}` : ''}</span><button type="button" className="small ghost" disabled={busy} onClick={() => stop(e.id)}>Stop</button></div>
                ))}
                {panel.embeds_allowed && !code && <div><button type="button" disabled={busy} onClick={makeCode}>Make embed code</button></div>}
              </Section>
            </>
          )}
        </>
      )}
    </Drawer>
  );
}
