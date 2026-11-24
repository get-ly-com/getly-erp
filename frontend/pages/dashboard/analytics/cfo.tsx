import AppShell from '@/components/AppShell';
import CeoBookQuality from '@/components/CeoBookQuality';
import { Stat } from '@/components/PlanningKit';
import RoleView from '@/components/RoleView';
import { money } from '@/lib/planning';

// CFO view (migration 938): cash, runway, the 13-week low point, the cash cycle, margins, money owed both ways,
// net sales tax, book quality, finance alerts, the finance part of the 90-day plan and the CFO's reports.

const n = (v: unknown) => (v === undefined || v === null || v === '' ? undefined : Number(v));
const text = (v: unknown) => (v === undefined || v === null || v === '' ? '—' : String(v));

export default function CfoPage() {
  return (
    <AppShell>
      <RoleView fn="cfo_overview" title="CFO view" role="CFO" scope="finance" planTitle="Finance plan, next 90 days"
        line="Cash, margins, money owed both ways and how far the books can be trusted, from your own ledger."
        clear="Cash, margins and collections are within target"
        top={<CeoBookQuality />}
        render={(m, base) => {
          const runway = n(m.runway); const low = n(m.cash_low); const nm = n(m.net_margin); const od = n(m.ar_overdue_pct); const score = n(m.book_score);
          return (
            <>
              <div className="stats">
                <Stat label="Cash" value={money(n(m.cash), base)} note={`Spending ${money(n(m.burn), base)} a month`} />
                <Stat label="Cash runway" value={runway === undefined ? '—' : `${runway} months`} tone={runway === undefined ? undefined : runway < 3 ? 'bad' : runway < 6 ? 'warn' : 'good'} note="At the current spend" />
                <Stat label="Lowest cash, next 13 weeks" value={money(low, base)} tone={low === undefined ? undefined : low < 0 ? 'bad' : 'good'}
                  note={m.cash_low_week ? `Week of ${new Date(String(m.cash_low_week)).toLocaleDateString(undefined, { day: 'numeric', month: 'short' })}` : 'From the 13-week forecast'} />
                <Stat label="Net margin, 30 days" value={nm === undefined ? '—' : `${nm}%`} tone={nm === undefined ? undefined : nm < 0 ? 'bad' : nm < 5 ? 'warn' : 'good'}
                  note={`Sales ${money(n(m.revenue_30d), base)}, profit ${money(n(m.profit_30d), base)}`} />
              </div>
              <div className="stats">
                <Stat label="Gross margin, 90 days" value={n(m.gross_margin_90d) === undefined ? '—' : `${m.gross_margin_90d}%`} note="Sales less cost of sales" />
                <Stat label="Customers owe you" value={money(n(m.ar), base)} tone={od === undefined ? undefined : od > 30 ? 'bad' : od > 15 ? 'warn' : undefined}
                  note={`${money(n(m.ar_overdue), base)} overdue${od !== undefined ? ` (${od}%)` : ''}`} />
                <Stat label="Supplier bills past due" value={money(n(m.ap_overdue), base)} tone={Number(m.ap_overdue || 0) > 0 ? 'warn' : undefined} note={`You owe suppliers ${text(m.ap)}`} />
                <Stat label="Net sales tax, 90 days" value={money(n(m.tax_net_90d), base)} note="Tax collected less tax you can reclaim" />
              </div>
              <div className="stats">
                <Stat label="Days to get paid (DSO)" value={m.dso_30 !== undefined && m.dso_30 !== null ? `${m.dso_30} days` : text(m.dso)}
                  note={m.dso_30 !== undefined && m.dso_30 !== null ? `On the last 30 days of sales. On 90 days: ${text(m.dso)} (used in the cash cycle)` : 'On 90 days of sales'} />
                <Stat label="Days to pay suppliers (DPO)" value={text(m.dpo)} />
                <Stat label="Days of stock (DIO)" value={text(m.dio)} />
                <Stat label="Cash cycle" value={text(m.cycle)} note={`Working capital tied up: ${text(m.wc)}`} />
              </div>
              <div className="stats">
                <Stat label="Book quality" value={score === undefined ? '—' : `${score} / 100`} tone={score === undefined ? undefined : score < 70 ? 'bad' : score < 90 ? 'warn' : 'good'} note="How far these numbers can be trusted" />
              </div>
            </>
          );
        }} />
    </AppShell>
  );
}
