import Link from 'next/link';
import { Card } from '@/components/PlanningKit';
import UiStat from '@/components/ui/Stat';
import { formatDate, money } from '@/lib/api';
import { count, plural } from '@/lib/format';

// The one-page AI staff audit report (planning.staff_audit, migration 4914).
// Every number comes from what the AI staff found in this company's own records.

export type AuditMoney = { group: 'owed' | 'sales' | 'spend'; label: string; amount: number; jobs: number };
export type AuditTop = { agent: string; staff: string; what: string; found: number; auto: boolean; amount: number | null };
export type AuditStaff = { staff: string; title: string; found: number; hours: number; on_its_own: number | null; duties: { name: string; found: number; auto: boolean }[] };
export type Audit = {
  id?: string; run_at: string | null; staff_checked: number; currency: string; found: number; hours: number;
  on_its_own: number; money: AuditMoney[]; top: AuditTop[]; staff: AuditStaff[];
};

export default function AuditReport({ audit, company }: { audit: Audit; company: string }) {
  const working = audit.staff.filter((s) => s.found > 0);
  const moneyLines = audit.money.filter((m) => m.amount > 0);

  if (audit.found === 0) {
    return (
      <Card title="Your AI staff audit">
        <p style={{ margin: 0 }}>Your AI staff checked {plural(audit.staff_checked, 'part', 'parts')} of the business and found nothing that needs doing.
          That usually means there isn&apos;t enough data in yet. <Link href="/dashboard/import">Bring in more of your records</Link> and run it again.</p>
      </Card>
    );
  }

  return (
    <div className="stack" id="audit-report">
      <Card title={`AI staff audit for ${company}`} aside={audit.run_at ? formatDate(audit.run_at) : undefined}>
        <p style={{ marginTop: 0, fontSize: '1.15rem' }}>
          Your AI staff found <strong className="num">{count(audit.found)}</strong> jobs in your own records, across {plural(working.length, 'part', 'parts')} of the business.
          {audit.on_its_own > 0 && <> <strong className="num">{count(audit.on_its_own)}</strong> of them they could finish on their own, once you allow it.</>}
        </p>
        <div className="stats">
          <UiStat label="Jobs found" value={count(audit.found)} />
          <UiStat label="Hours to find and prepare them" value={`${audit.hours.toLocaleString()} h`} note="Estimate: a few minutes for each job a person would otherwise find and get ready by hand" />
          <UiStat label="Could be done on their own" value={count(audit.on_its_own)} note="Reminders, follow-ups, chasing and approvals inside limits you set" />
        </div>
      </Card>

      {moneyLines.length > 0 && (
        <Card title="Money involved">
          <div className="stats">
            {moneyLines.map((m) => <UiStat key={m.group} label={m.label} value={money(m.amount, audit.currency)} note={plural(m.jobs, 'job')} />)}
          </div>
          <p className="muted small" style={{ marginBottom: 0 }}>From the invoices, quotes, bills and orders in your records, in {audit.currency}. Amounts in other currencies are left out.</p>
        </Card>
      )}

      <Card title="Biggest jobs they found">
        <table>
          <thead><tr><th>Job</th><th>Who handles it</th><th className="num">Amount</th><th>On its own?</th></tr></thead>
          <tbody>
            {audit.top.map((t) => (
              <tr key={`${t.agent}-${t.what}`}>
                <td>{t.what}</td>
                <td>{t.staff}</td>
                <td className="num">{t.amount ? money(t.amount, audit.currency) : '—'}</td>
                <td>{t.auto ? 'Yes, once allowed' : 'Prepared for a person'}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </Card>

      <Card title="Each AI staff member">
        <table>
          <thead><tr><th>AI staff</th><th className="num">Jobs</th><th className="num">Hours</th><th>What they found</th></tr></thead>
          <tbody>
            {working.map((s) => (
              <tr key={s.staff}>
                <td>{s.title}</td>
                <td className="num">{count(s.found)}</td>
                <td className="num">{s.hours.toLocaleString()} h</td>
                <td className="small">{s.duties.filter((d) => d.found > 0).map((d) => `${d.name} · ${count(d.found)}`).join(', ')}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </Card>
    </div>
  );
}
