import Link from 'next/link';
import { useEffect, useState } from 'react';
import Icon from '@/components/Icon';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import { plural } from '@/lib/format';

// "My Work" on Today: the signed-in person's own leave, expense claims and attendance, with one tap to each.
// Shows only for someone with an employee record in this company; hidden otherwise.
type Work = {
  employee: boolean;
  leave_pending?: number;
  next_leave?: { start: string; end: string; days: number } | null;
  claims_pending?: number;
  claims_pending_amount?: number;
  claims_to_be_paid?: number;
  last_payslip?: { id: string; period: string; pay_date: string | null; net: number } | null;
};

export default function MyWork({ tenant }: { tenant: string }) {
  const [work, setWork] = useState<Work | null>(null);
  useEffect(() => {
    if (!tenant) return;
    rpc<Work>('hr', 'my_work').then(setWork, () => setWork(null));
  }, [tenant]);

  if (!work?.employee) return null;
  const leave = work.leave_pending
    ? `${plural(work.leave_pending, 'request')} waiting for approval`
    : work.next_leave ? `Next: ${formatDate(work.next_leave.start)} to ${formatDate(work.next_leave.end)}` : 'Nothing booked';
  const claims = work.claims_pending
    ? `${plural(work.claims_pending, 'claim')} waiting · ${money(work.claims_pending_amount || 0)}`
    : work.claims_to_be_paid ? `${plural(work.claims_to_be_paid, 'claim')} approved, to be paid` : 'Nothing waiting';

  const tiles = [
    { href: '/dashboard/hr/leave', icon: 'leave', title: 'My leave', note: leave, action: 'Request leave' },
    { href: '/dashboard/hr/expenses', icon: 'money', title: 'My expenses', note: claims, action: 'Claim an expense' },
    { href: '/dashboard/hr/attendance', icon: 'clock', title: 'My time', note: 'Clock in and out, see your hours', action: 'Open' },
    { href: '/dashboard/hr/my-benefits', icon: 'team', title: 'My benefits', note: 'Join or change plans, add dependants, see your monthly cost', action: 'Open' },
    ...(work.last_payslip ? [{
      href: `/dashboard/hr/payslip/${work.last_payslip.id}`, icon: 'paid', title: 'My payslip',
      note: `${work.last_payslip.period} · ${money(work.last_payslip.net)} net${work.last_payslip.pay_date ? ` · paid ${formatDate(work.last_payslip.pay_date)}` : ''}`,
      action: 'View'
    }] : [])
  ];

  return (
    <section className="card todo" aria-labelledby="mywork-title">
      <h2 id="mywork-title">My work</h2>
      <ul className="stack" style={{ listStyle: 'none', padding: 0, margin: 0, gap: 8 }}>
        {tiles.map((t) => (
          <li key={t.href}>
            <Link href={t.href} className="row" style={{ display: 'flex', alignItems: 'center', gap: 12, textDecoration: 'none', color: 'inherit' }}>
              <Icon name={t.icon} size={18} />
              <span style={{ flex: 1 }}>
                <strong>{t.title}</strong>
                <span className="muted small" style={{ display: 'block' }}>{t.note}</span>
              </span>
              <span className="small">{t.action} →</span>
            </Link>
          </li>
        ))}
      </ul>
    </section>
  );
}
