import Link from 'next/link';
import { useState } from 'react';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';

// "Add to plan" for the consulting reports (migration 1113): puts a finding and its steps into the 90-day CEO plan.
// Adding the same finding again updates the open item. Owners and admins only (the database checks).

export type PlanItem = {
  report: 'diagnostic' | 'customer_profit' | 'cost_cut' | 'pricing' | 'staff' | 'growth' | 'strategic_review';
  fkey: string; title: string; why?: string; steps?: string[]; impact?: number | null; link?: string; days?: number;
  metric?: 'ar_overdue' | 'ar_overdue_pct' | 'dso_days' | 'top_customer_share_pct' | 'revenue_growth_pct' | 'net_margin_pct' | 'expenses_30d' | 'ap_overdue';
  direction?: 'up' | 'down'; target?: number;
};

export default function AddToPlan({ item }: { item: PlanItem }) {
  const [state, setState] = useState<'idle' | 'busy' | 'added'>('idle');
  const add = async () => {
    setState('busy');
    try {
      const r = await rpc<{ id: string; updated: boolean; measured: boolean }>('analytics', 'ceo_plan_add', {
        p_item: { report: item.report, key: item.fkey, title: item.title, why: item.why, steps: item.steps || [], impact: item.impact ?? null,
          link: item.link, days: item.days, metric: item.metric, direction: item.direction, target: item.target }
      });
      setState('added');
      toast.info(r.updated ? 'Plan item updated' : 'Added to your 90-day plan', {
        detail: r.measured ? 'Progress is measured from your books.' : 'Mark it done in the plan when it is finished.'
      });
    } catch (err: any) {
      setState('idle');
      toast.error(err.message || 'Could not add to the plan');
    }
  };
  if (state === 'added') return <p className="small no-print">In your plan. <Link href="/dashboard/analytics/ceo">Open the plan</Link></p>;
  return <button type="button" className="small no-print" disabled={state === 'busy'} onClick={add}>{state === 'busy' ? 'Adding…' : 'Add to plan'}</button>;
}
