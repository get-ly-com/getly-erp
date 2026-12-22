import { BarChart, InsightCard, InsightsRow } from '@/components/AccountingKit';
import EmptyState from '@/components/EmptyState';
import { Count, KIND_LABEL, Stats, countryName, ruleText } from '@/lib/shieldScreen';
import { RuleKind } from '@/lib/shield';

const number = (n: number) => Number(n || 0).toLocaleString();

export default function ShieldDashboard({ stats, days, onDays }: { stats: Stats; days: number; onDays: (days: number) => void }) {
  const day = (iso: string) => new Date(`${iso}T00:00:00Z`).toLocaleDateString(undefined, { day: 'numeric', month: 'short', timeZone: 'UTC' });
  // 90 bars don't fit, so longer periods are shown by week
  const size = days > 31 ? 7 : 1;
  const bars = stats.by_day.reduce<{ label: string; value: number }[]>((list, d, i) => (
    i % size === 0 ? [...list, { label: day(d.day), value: Number(d.hits) }]
      : [...list.slice(0, -1), { ...list[list.length - 1], value: list[list.length - 1].value + Number(d.hits) }]), []);
  const shown = bars.map((b, i) => ({ ...b, label: bars.length > 10 && i % 5 ? '' : b.label }));

  return (
    <div className="stack">
      <div className="row" style={{ gap: 12, flexWrap: 'wrap' }}>
        <Tile label="Blocked today (UTC)" value={stats.today} />
        <Tile label={`Blocked in ${days} days`} value={stats.total} />
        <Tile label="Different addresses" value={stats.addresses} />
        <label className="stack" style={{ gap: 4 }}>Period
          <select value={days} onChange={(e) => onDays(Number(e.target.value))}>
            <option value={7}>7 days</option><option value={30}>30 days</option><option value={90}>90 days</option>
          </select>
        </label>
      </div>
      {stats.total === 0
        ? <section className="card"><EmptyState icon="governance" title="Nobody blocked in this period" line="Blocked visits show up here with the reason, the address and the page they tried to open." compact /></section>
        : <>
          <InsightsRow>
            <InsightCard title={size === 7 ? 'Blocked visits by week' : 'Blocked visits by day'}><BarChart data={shown} format={(v) => `${number(v)} blocked`} /></InsightCard>
            <InsightCard title="Why they were blocked"><Ranking list={stats.by_kind} name={(n) => KIND_LABEL[n as RuleKind] || n} /></InsightCard>
          </InsightsRow>
          <InsightsRow>
            <InsightCard title="Countries"><Ranking list={stats.by_country} name={(n) => (n === '??' ? 'Not known' : countryName(n))} /></InsightCard>
            <InsightCard title="Most blocked addresses"><Ranking list={stats.top_ips} name={(n) => n} /></InsightCard>
          </InsightsRow>
          <section className="card stack">
            <h2>Latest blocked visits</h2>
            <div className="table-wrap"><table>
              <thead><tr><th>Last seen</th><th>Address</th><th>Country</th><th>Browser and system</th><th>Reason</th><th>Page</th><th>Times that hour</th></tr></thead>
              <tbody>{stats.recent.map((h) => (
                <tr key={h.id}>
                  <td style={{ whiteSpace: 'nowrap' }}>{new Date(h.last_at).toLocaleString()}</td>
                  <td>{h.ip}</td>
                  <td>{h.country ? countryName(h.country) : 'Not known'}</td>
                  <td>{h.browser}, {h.os}</td>
                  <td>{KIND_LABEL[h.kind]}<div className="muted small">{ruleText(h.kind, h.value)}</div></td>
                  <td style={{ overflowWrap: 'anywhere' }}>{h.path}</td>
                  <td>{number(h.hits)}</td>
                </tr>
              ))}</tbody>
            </table></div>
            <p className="muted small">Blocked visits are kept for 90 days, then deleted.</p>
          </section>
        </>}
    </div>
  );
}

const Tile = ({ label, value }: { label: string; value: number }) => (
  <section className="card" style={{ flex: '1 1 160px' }}><div className="muted small">{label}</div><strong style={{ fontSize: 22 }}>{number(value)}</strong></section>
);

function Ranking({ list, name }: { list: Count[]; name: (n: string) => string }) {
  return (
    <table><tbody>{list.map((c) => <tr key={c.name}><td>{name(c.name)}</td><td style={{ textAlign: 'right' }}>{number(c.hits)}</td></tr>)}</tbody></table>
  );
}
