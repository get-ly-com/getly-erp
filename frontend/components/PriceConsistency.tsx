import NewTag from '@/components/NewTag';
import { Fragment, useCallback, useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// Price list consistency (migration 6180): the same item priced differently across price lists, the shop and the
// channels it was sold on, with no customer group, dated list, sale or commission to explain it; plus sales at a
// price that is on no list. Owners, admins and accountants read; owners and admins set the tolerance and mark
// an item as "on purpose". Hides itself until 6180 is applied or when the role cannot read it.

type Point = { kind: string; label: string; price: number; qty: number | null; lines: number | null; explained: string | null };
type Diff = { item_id: string; name: string; sku: string | null; low: number; high: number; spread_pct: number; money_below_list: number | null; why: string; points: Point[] };
type Off = { item_id: string; name: string; sku: string | null; price: number; nearest_list: number; gap_pct: number; direction: 'below' | 'above'; lines: number; qty: number; customers: number; last_on: string; example: string; money_below_list: number };
type View = {
  currency: string; tolerance_pct: number; items_checked: number; sentence: string; can_edit: boolean;
  differences: Diff[]; differences_total: number; differences_money: number;
  off_list: Off[]; off_list_total: number; off_list_money: number; explained: Record<string, number>;
};

export default function PriceConsistency() {
  const [v, setV] = useState<View | null>(null);
  const [tol, setTol] = useState('5');
  const [busy, setBusy] = useState(false);
  const [open, setOpen] = useState<string | null>(null);

  const load = useCallback(() => {
    rpc<View>('analytics', 'price_consistency').then((x) => { setV(x); setTol(String(x.tolerance_pct)); }).catch(() => setV(null));
  }, []);
  useEffect(load, [load]);

  if (!v) return null;
  const m = (n: number) => money(n, v.currency, 2);
  const clean = v.differences_total === 0 && v.off_list_total === 0;

  const saveTol = async () => {
    setBusy(true);
    try {
      await rpc('analytics', 'price_consistency_set', { p_pct: Number(tol) });
      toast.success('Tolerance saved');
      load();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); } finally { setBusy(false); }
  };
  const onPurpose = async (id: string, name: string) => {
    setBusy(true);
    try {
      await rpc('analytics', 'price_consistency_ack', { p_item: id, p_on: true });
      toast.success(`${name} marked as priced differently on purpose`);
      load();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); } finally { setBusy(false); }
  };

  return (
    <div id="price-consistency">
      <Card title={<><NewTag />Price list consistency</>} aside={<span className="muted small">{v.items_checked} items checked</span>}>
        <p style={{ marginTop: 0 }}>{v.sentence}</p>
        <p className="muted small">
          A difference is left alone when a customer group list, a dated list, a shop sale or a marketplace commission explains it
          {Object.keys(v.explained).length > 0 ? ` (${Object.entries(v.explained).map(([k, n]) => `${n} ${k.toLowerCase()}`).join(', ')})` : ''}.
          Differences under {v.tolerance_pct}% are ignored.
        </p>
        {v.can_edit && (
          <p className="small">
            Ignore differences under{' '}
            <input type="number" min={0} max={50} step={0.5} value={tol} style={{ width: 70 }} disabled={busy} onChange={(e) => setTol(e.target.value)} /> %{' '}
            {Number(tol) !== v.tolerance_pct && tol !== '' && <button type="button" className="button small" disabled={busy} onClick={saveTol}>Save</button>}
          </p>
        )}
        {clean && <p className="muted">Nothing to fix. Weekly check, Mondays.</p>}

        {v.differences.length > 0 && (
          <>
            <h4>Priced differently with no rule behind it ({v.differences_total})</h4>
            <div className="table-wrap"><table>
              <thead><tr><th>Item</th><th className="num">Lowest</th><th className="num">Highest</th><th className="num">Apart</th><th>Sold below list</th><th /></tr></thead>
              <tbody>{v.differences.map((d) => (
                <Fragment key={d.item_id}>
                  <tr>
                    <td>{d.name}{d.sku ? <span className="muted small"> {d.sku}</span> : null}</td>
                    <td className="num">{m(d.low)}</td><td className="num">{m(d.high)}</td><td className="num">{d.spread_pct}%</td>
                    <td className="num">{d.money_below_list ? m(d.money_below_list) : '-'}</td>
                    <td>
                      <button type="button" className="button small ghost" onClick={() => setOpen(open === d.item_id ? null : d.item_id)}>{open === d.item_id ? 'Hide' : 'Where'}</button>
                      {v.can_edit && <button type="button" className="button small ghost" disabled={busy} onClick={() => onPurpose(d.item_id, d.name)}>On purpose</button>}
                    </td>
                  </tr>
                  {open === d.item_id && (
                    <tr><td colSpan={6} className="small">
                      {d.points.map((p, i) => (
                        <div key={i}>{p.label}: <b>{m(p.price)}</b>{p.kind === 'sold' ? ` (sold, ${p.qty} units on ${p.lines} lines, last 90 days)` : ''}
                          {p.explained ? <span className="muted"> - explained: {p.explained}</span> : <span style={{ color: 'var(--danger, #b42318)' }}> - no rule explains it</span>}</div>
                      ))}
                    </td></tr>
                  )}
                </Fragment>
              ))}</tbody>
            </table></div>
          </>
        )}

        {v.off_list.length > 0 && (
          <>
            <h4>Sold at a price that is on no list ({v.off_list_total})</h4>
            <div className="table-wrap"><table>
              <thead><tr><th>Item</th><th className="num">Sold at</th><th className="num">Nearest list</th><th className="num">Lines</th><th>Last</th><th className="num">Below list</th></tr></thead>
              <tbody>{v.off_list.map((o) => (
                <tr key={`${o.item_id}-${o.price}`}>
                  <td>{o.name}</td><td className="num">{m(o.price)}</td>
                  <td className="num">{m(o.nearest_list)} <span className="muted small">{o.gap_pct > 0 ? '+' : ''}{o.gap_pct}%</span></td>
                  <td className="num">{o.lines}</td><td className="small">{o.example}</td>
                  <td className="num">{o.direction === 'below' ? m(o.money_below_list) : '-'}</td>
                </tr>
              ))}</tbody>
            </table></div>
          </>
        )}
        <p className="muted small">
          Last 90 days. Sales with a line discount or a discount code are left out (see pricing leakage above). The two lists can mention the same item; amounts are not added together.
          Locations are not compared: the ERP keeps no price per location.
        </p>
      </Card>
    </div>
  );
}
