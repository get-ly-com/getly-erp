import { createClient } from '@supabase/supabase-js';

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_ROLE_KEY!
);

export interface EconomicZone {
  id: string;
  industry: string;
  members: string[];
  benefits: string[];
  marginImprovement: number;
}

export async function createZone(
  tenantId: string,
  industry: string,
  initialMembers: string[]
): Promise<EconomicZone> {
  const { data: zone } = await supabase
    .from('economic_zones')
    .insert([
      {
        tenant_id: tenantId,
        industry,
        members: initialMembers,
        created_at: new Date().toISOString(),
      },
    ])
    .select()
    .single();

  return {
    id: zone.id,
    industry,
    members: initialMembers,
    benefits: ['collective_purchasing', 'staff_sharing', 'joint_marketing'],
    marginImprovement: 5, // 5% initial estimate
  };
}

export async function autoAddMembers(zoneId: string): Promise<void> {
  // Get zone details
  const { data: zone } = await supabase
    .from('economic_zones')
    .select('industry, tenant_id')
    .eq('id', zoneId)
    .single();

  if (!zone) return;

  // Find companies in same industry that aren't in zone
  const { data: potentialMembers } = await supabase
    .from('autonomous_companies')
    .select('id')
    .eq('tenant_id', zone.tenant_id)
    .eq('industry', zone.industry);

  const currentMembers = zone.members || [];

  for (const company of potentialMembers || []) {
    if (!currentMembers.includes(company.id)) {
      currentMembers.push(company.id);

      // Add collective purchasing opportunity
      await supabase.from('zone_purchasing').insert([
        {
          zone_id: zoneId,
          company_id: company.id,
          discount_rate: 0.1, // 10% volume discount
          created_at: new Date().toISOString(),
        },
      ]);
    }
  }

  // Update zone members
  await supabase
    .from('economic_zones')
    .update({ members: currentMembers })
    .eq('id', zoneId);
}

export async function getZonesByIndustry(
  tenantId: string,
  industry: string
): Promise<EconomicZone[]> {
  const { data: zones } = await supabase
    .from('economic_zones')
    .select('*')
    .eq('tenant_id', tenantId)
    .eq('industry', industry);

  return zones?.map((z: any) => ({
    id: z.id,
    industry: z.industry,
    members: z.members || [],
    benefits: ['collective_purchasing', 'staff_sharing', 'joint_marketing'],
    marginImprovement: calculateMarginImprovement(z.members?.length || 0),
  })) || [];
}

function calculateMarginImprovement(memberCount: number): number {
  // More members = better economies of scale
  return Math.min(5 + memberCount * 0.5, 20); // Cap at 20%
}

export async function getCollectivePurchasingDiscounts(
  zoneId: string
): Promise<Array<{ supplier: string; discount: number; volume: number }>> {
  const { data: purchasing } = await supabase
    .from('zone_purchasing')
    .select('*')
    .eq('zone_id', zoneId);

  if (!purchasing) return [];

  // Aggregate purchasing data
  const aggregated = new Map<
    string,
    { discount: number; volume: number; count: number }
  >();

  for (const purchase of purchasing) {
    const key = `supplier-${purchase.company_id}`;
    const existing = aggregated.get(key) || { discount: 0.1, volume: 0, count: 0 };

    aggregated.set(key, {
      discount: existing.discount + 0.01, // Increase discount with more purchases
      volume: existing.volume + 1000,
      count: existing.count + 1,
    });
  }

  return Array.from(aggregated.entries()).map(([supplier, data]) => ({
    supplier,
    discount: Math.min(data.discount, 0.3), // Cap at 30%
    volume: data.volume,
  }));
}

export async function getZoneMetrics(zoneId: string): Promise<{
  memberCount: number;
  marginLift: number;
  effectiveness: number;
}> {
  const { data: zone } = await supabase
    .from('economic_zones')
    .select('members')
    .eq('id', zoneId)
    .single();

  if (!zone) {
    return { memberCount: 0, marginLift: 0, effectiveness: 0 };
  }

  const memberCount = zone.members?.length || 0;
  const marginLift = calculateMarginImprovement(memberCount);

  return {
    memberCount,
    marginLift,
    effectiveness: 70 + memberCount * 2, // Effectiveness increases with members
  };
}

export async function getActiveZoneOperations(
  zoneId: string
): Promise<Array<{ operationType: string; companies: number; savings: number }>> {
  const metrics = await getZoneMetrics(zoneId);

  return [
    {
      operationType: 'collective_purchasing',
      companies: metrics.memberCount,
      savings: metrics.memberCount * 5000, // $5k savings per company
    },
    {
      operationType: 'staff_sharing',
      companies: Math.floor(metrics.memberCount * 0.6),
      savings: metrics.memberCount * 3000,
    },
    {
      operationType: 'joint_marketing',
      companies: metrics.memberCount,
      savings: metrics.memberCount * 2000,
    },
  ];
}

export async function getAllZones(tenantId: string): Promise<EconomicZone[]> {
  const { data: zones } = await supabase
    .from('economic_zones')
    .select('*')
    .eq('tenant_id', tenantId);

  return zones?.map((z: any) => ({
    id: z.id,
    industry: z.industry,
    members: z.members || [],
    benefits: ['collective_purchasing', 'staff_sharing', 'joint_marketing'],
    marginImprovement: calculateMarginImprovement(z.members?.length || 0),
  })) || [];
}
