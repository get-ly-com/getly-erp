import Link from 'next/link';
import { useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import styles from '@/styles/core.module.css';

// Country pack changes (migration 1636). "notice" is the Today card: rule changes since the company last
// acknowledged, for its own countries only. "section" is the Changes list on the Countries page.
// Owners and admins acknowledge; everyone else reads. Hides itself if the functions are not available,
// so both pages are unchanged until 1636 is applied.

type Line = { area: string; kind: 'added' | 'removed' | 'changed'; label: string; old: string | null; new: string | null; from: string | null };
type Change = {
  id: number; code: string; name: string; pack: string; old_version: number | null; new_version: number | null;
  changed_at: string; source: string | null; changes: Line[]; effective: string[]; is_new?: boolean;
};
type Notices = { can_acknowledge: boolean; acknowledged_at: string | null; total: number; through_id: number | null; changes: Change[]; rule_check: { code: string; name: string; diffs: unknown[] }[] };
type History = { tracked_since: string | null; changes: Change[] };

const AREA: Record<string, string> = {
  sales_tax: 'Sales tax', withholding: 'Withholding', corporate_tax: 'Corporate tax', einvoicing: 'E-invoicing',
  payroll: 'Payroll', status: 'Pack status', other: 'Other'
};

const lineText = (l: Line) => {
  if (l.kind === 'added') return l.new ? `Added: ${l.new}` : 'Added';
  if (l.kind === 'removed') return l.old ? `Removed (was ${l.old})` : 'Removed';
  if (l.old === null && l.new === null) return 'Updated';
  return `${l.old ?? 'None'} to ${l.new ?? 'None'}`;
};

const versions = (c: Change) => (c.new_version !== null && c.old_version !== null && c.new_version !== c.old_version
  ? ` · version ${c.old_version} to ${c.new_version}` : '');

function ChangeLines({ c }: { c: Change }) {
  return (
    <div className="table-wrap">
      <table>
        <thead><tr><th>Area</th><th>Rule</th><th>Change</th><th>Starts</th></tr></thead>
        <tbody>
          {c.changes.map((l, i) => (
            <tr key={i}>
              <td className="small">{AREA[l.area] || l.area}</td>
              <td>{l.label}</td>
              <td>{lineText(l)}</td>
              {/* only the pack's own date fields; nothing is guessed */}
              <td className="small">{l.from ? formatDate(l.from) : <span className="muted">Not stated</span>}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

export default function CountryPackChanges({ variant, reloadKey }: { variant: 'notice' | 'section'; reloadKey?: unknown }) {
  const [notices, setNotices] = useState<Notices | null>(null);
  const [history, setHistory] = useState<History | null>(null);
  const [failed, setFailed] = useState(false);
  const [busy, setBusy] = useState(false);
  const [open, setOpen] = useState(false);

  const load = () => Promise.all([
    rpc<Notices>('core', 'country_pack_notices'),
    variant === 'section' ? rpc<History>('core', 'country_pack_history', { p_limit: 30 }) : Promise.resolve(null)
  ]).then(([n, h]) => { setNotices(n); setHistory(h); setFailed(false); }).catch(() => setFailed(true));

  useEffect(() => { load(); }, [reloadKey]); // eslint-disable-line react-hooks/exhaustive-deps

  const acknowledge = async () => {
    if (!notices?.through_id) return;
    setBusy(true);
    try {
      await rpc('core', 'country_pack_acknowledge', { p_through: notices.through_id });
      toast.success('Marked as seen', { detail: 'You will be told again when a pack you use changes.' });
      await load();
    } catch (err: any) {
      toast.error('Couldn’t mark changes as seen', { detail: err.message });
    } finally { setBusy(false); }
  };

  if (failed || !notices) return null;
  const differs = notices.rule_check.reduce((n, r) => n + r.diffs.length, 0);
  const countries = Array.from(new Set(notices.changes.map((c) => c.name)));

  if (variant === 'notice') {
    if (notices.total === 0) return null;
    return (
      <section className="card todo" aria-labelledby="pack-changes-title">
        <div className={styles.head}>
          <div>
            <h2 id="pack-changes-title">Country rules changed</h2>
            <p className="muted small">
              {notices.total} {notices.total === 1 ? 'change' : 'changes'} to the country {countries.length === 1 ? 'pack' : 'packs'} you use
              ({countries.join(', ')}) since {notices.acknowledged_at ? `you last checked on ${formatDate(notices.acknowledged_at)}` : 'you started using them'}.
              {differs > 0 ? ` The rule check finds ${differs} ${differs === 1 ? 'rate' : 'rates'} in your company that ${differs === 1 ? 'differs' : 'differ'} from the latest pack.` : ''}
              {' '}Nothing has been changed in your company.
            </p>
          </div>
        </div>
        <ul className="small">
          {notices.changes.slice(0, 5).map((c) => (
            <li key={c.id}>
              <strong>{c.name}</strong>, {formatDate(c.changed_at)}: {c.changes.slice(0, 3).map((l) => l.label).join(', ')}
              {c.changes.length > 3 ? ` and ${c.changes.length - 3} more` : ''}
              {c.effective.length > 0 ? ` (pack says from ${c.effective.map((d) => formatDate(d)).join(', ')})` : ''}
            </li>
          ))}
        </ul>
        <div className={styles.actions}>
          <Link href="/dashboard/countries#pack-changes" className="button small primary">See changes and rule check</Link>
          {notices.can_acknowledge
            ? <button type="button" className="small ghost" disabled={busy} onClick={acknowledge}>Mark as seen</button>
            : <span className="muted small">An owner or admin can mark these as seen.</span>}
        </div>
      </section>
    );
  }

  const list = history?.changes || [];
  const shown = open ? list : list.slice(0, 5);
  return (
    <section className="card" id="pack-changes" aria-labelledby="pack-changes-head">
      <div className={styles.head}>
        <div>
          <h2 id="pack-changes-head">Changes</h2>
          <p className="muted small">
            What changed in the country packs you use: sales tax, withholding, corporate tax, e-invoicing and payroll.
            {history?.tracked_since ? ` Changes are recorded from ${formatDate(history.tracked_since)}.` : ''}
            {' '}A start date is shown only when the pack gives one. <a href="#rule-check">Rule check</a> compares your own rates with the latest pack.
          </p>
        </div>
        {notices.total > 0 && notices.can_acknowledge && (
          <button type="button" className="small" disabled={busy} onClick={acknowledge}>Mark {notices.total} as seen</button>
        )}
      </div>
      {list.length === 0 ? (
        <p className="small muted">No changes to your countries’ packs since recording started.</p>
      ) : (
        <div className="stack">
          {shown.map((c) => (
            <div key={c.id}>
              <div className={styles.packHead}>
                <strong>{c.name}{c.is_new ? <span className="badge pending" style={{ marginLeft: 8 }}>New</span> : null}</strong>
                <span className="small muted">{c.pack} · {formatDate(c.changed_at)}{versions(c)}{c.source ? ` · ${c.source}` : ''}</span>
              </div>
              <ChangeLines c={c} />
            </div>
          ))}
          {list.length > 5 && (
            <button type="button" className="small ghost" onClick={() => setOpen(!open)}>{open ? 'Show fewer' : `Show all ${list.length}`}</button>
          )}
        </div>
      )}
      {notices.total > 0 && !notices.can_acknowledge && <p className="muted small">An owner or admin can mark these as seen.</p>}
      <p className="muted small">Packs can be wrong or out of date. Confirm a change with your adviser or the tax authority before you rely on it.</p>
    </section>
  );
}
