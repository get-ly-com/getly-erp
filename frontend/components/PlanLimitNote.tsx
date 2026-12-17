// The free plan's "X of Y used" line, shown on the team, industries, modules and countries
// screens. A paid company (or any plan whose limit is null, i.e. unlimited) never sees this.
//   <PlanLimitNote plan={team.plan} used={team.members.length} limit={team.users_limit} thing="people" />
// atPlanCap tells a screen when to disable the button that would add one more, instead of
// letting the person click it and read the database's error back.

export const UPGRADE_HREF = 'mailto:support@erpjoy.com?subject=Upgrade%20my%20ErpJoy%20plan';

export const atPlanCap = (plan: string | null | undefined, used: number, limit: number | null | undefined): boolean =>
  plan === 'free' && limit != null && used >= limit;

export default function PlanLimitNote({ plan, used, limit, thing }: {
  plan?: string | null;
  used: number;
  limit: number | null | undefined;
  thing: string;
}) {
  if (plan !== 'free' || limit == null) return null;
  const atCap = used >= limit;
  return (
    <p className="notice" role="status">
      <strong>Free plan:</strong> {used} of {limit} {thing} used.{atCap ? ' You’ve reached the limit.' : ''}{' '}
      <a href={UPGRADE_HREF}>Ask about upgrading</a>
    </p>
  );
}
