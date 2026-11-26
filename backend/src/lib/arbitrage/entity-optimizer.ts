import { createClient } from '@supabase/supabase-js';

interface EntityStructure {
  country: string;
  entityType: string;
  taxRate: number;
  complianceCost: number;
  setupCost: number;
  annualCost: number;
  setupDays: number;
  minShareholders: number;
  maxShareholders: number;
  foreignOwnershipAllowed: boolean;
}

interface OptimalStructureRecommendation {
  recommendation: string;
  primaryEntity: EntityStructure;
  holdingEntity?: EntityStructure;
  spvEntity?: EntityStructure;
  estimatedTotalCost: number;
  estimatedAnnualSavings: number;
  estimatedSetupDays: number;
  roiMonths: number;
  complexity: 'simple' | 'moderate' | 'complex';
  riskLevel: 'low' | 'medium' | 'high';
  considerations: string[];
}

export class EntityOptimizer {
  private supabase: ReturnType<typeof createClient>;
  private entityCache: Map<string, EntityStructure[]> = new Map();
  private cacheExpiry: number = 24 * 60 * 60 * 1000; // 24 hours
  private lastCacheRefresh: number = 0;

  constructor(supabaseUrl: string, supabaseKey: string) {
    this.supabase = createClient(supabaseUrl, supabaseKey);
  }

  /**
   * Recommend optimal entity structure for a transaction/company
   */
  async recommendOptimalStructure(
    transactionAmount: number,
    sourceCountry: string,
    targetCountry: string,
    businessType: string = 'general',
    expectedAnnualRevenue: number = 1000000
  ): Promise<OptimalStructureRecommendation> {
    try {
      // Load entity types for target country
      const targetEntities = await this.getEntityTypesForCountry(
        targetCountry
      );
      const sourceEntities = await this.getEntityTypesForCountry(
        sourceCountry
      );

      // Simple transaction: direct entity in target country
      if (transactionAmount < 10000) {
        return {
          recommendation: 'Direct Entity in Target Country',
          primaryEntity: targetEntities[0],
          estimatedTotalCost: targetEntities[0].setupCost,
          estimatedAnnualSavings: 0,
          estimatedSetupDays: targetEntities[0].setupDays,
          roiMonths: 999,
          complexity: 'simple',
          riskLevel: 'low',
          considerations: [
            'Direct structure with no optimization',
            'Suitable for low-value transactions',
          ],
        };
      }

      // Medium transaction: consider hub routing
      if (
        transactionAmount >= 10000 &&
        transactionAmount < 500000
      ) {
        const hubRecommendation = this.recommendHubStructure(
          transactionAmount,
          sourceCountry,
          targetCountry,
          targetEntities
        );
        return hubRecommendation;
      }

      // Large transaction: multi-layer structure
      return this.recommendMultiLayerStructure(
        transactionAmount,
        sourceCountry,
        targetCountry,
        expectedAnnualRevenue,
        targetEntities
      );
    } catch (error) {
      console.error('Error recommending entity structure:', error);
      // Fallback to direct
      return this.createDirectStructureRecommendation(targetCountry);
    }
  }

  /**
   * Recommend hub structure (e.g., route through UAE/SG)
   */
  private recommendHubStructure(
    amount: number,
    sourceCountry: string,
    targetCountry: string,
    targetEntities: EntityStructure[]
  ): OptimalStructureRecommendation {
    // Determine best hub
    let hubCountry = 'AE'; // Default to Dubai

    if (sourceCountry === 'CN' || sourceCountry === 'HK') {
      hubCountry = 'HK'; // HK better for China trade
    } else if (sourceCountry === 'IN') {
      hubCountry = 'SG'; // SG for India trade
    }

    const taxSavings = amount * 0.15; // Estimated 15% tax savings
    const setupCost = 3000; // Hub setup
    const annualCost = 600;

    return {
      recommendation: `Hub Structure through ${hubCountry}`,
      primaryEntity: {
        country: hubCountry,
        entityType: 'Free Zone Entity',
        taxRate: 0,
        complianceCost: 500,
        setupCost: 2500,
        annualCost: 500,
        setupDays: 5,
        minShareholders: 1,
        maxShareholders: 10,
        foreignOwnershipAllowed: true,
      },
      holdingEntity: targetEntities[0],
      estimatedTotalCost: setupCost,
      estimatedAnnualSavings: taxSavings,
      estimatedSetupDays: 10,
      roiMonths: Math.ceil(setupCost / (taxSavings / 12)),
      complexity: 'moderate',
      riskLevel: 'medium',
      considerations: [
        `Route through ${hubCountry} hub for 15% tax optimization`,
        'Requires proper documentation for substance',
        'Monitor changing regulations',
        'Consider treaty benefits',
      ],
    };
  }

  /**
   * Recommend multi-layer structure for large transactions
   */
  private recommendMultiLayerStructure(
    amount: number,
    sourceCountry: string,
    targetCountry: string,
    expectedAnnualRevenue: number,
    targetEntities: EntityStructure[]
  ): OptimalStructureRecommendation {
    // Typical multi-layer: Holding (Low Tax) + Operating (Jurisdiction) + SPV
    const holdingEntity: EntityStructure = {
      country: 'BV', // British Virgin Islands
      entityType: 'BVI Corporation',
      taxRate: 0,
      complianceCost: 500,
      setupCost: 1500,
      annualCost: 400,
      setupDays: 3,
      minShareholders: 1,
      maxShareholders: 999,
      foreignOwnershipAllowed: true,
    };

    const operatingEntity = targetEntities[0];

    const spvEntity: EntityStructure = {
      country: 'AE',
      entityType: 'Free Zone SPV',
      taxRate: 0,
      complianceCost: 600,
      setupCost: 3000,
      annualCost: 600,
      setupDays: 7,
      minShareholders: 1,
      maxShareholders: 50,
      foreignOwnershipAllowed: true,
    };

    const totalSetupCost =
      holdingEntity.setupCost +
      operatingEntity.setupCost +
      spvEntity.setupCost;
    const annualCost =
      holdingEntity.annualCost +
      operatingEntity.complianceCost +
      spvEntity.annualCost;

    const taxSavings = expectedAnnualRevenue * 0.25; // 25% tax savings
    const roiMonths = Math.ceil(totalSetupCost / (taxSavings / 12));

    return {
      recommendation: 'Multi-Layer Optimization Structure',
      primaryEntity: holdingEntity,
      holdingEntity: operatingEntity,
      spvEntity: spvEntity,
      estimatedTotalCost: totalSetupCost,
      estimatedAnnualSavings: taxSavings,
      estimatedSetupDays: 14,
      roiMonths: Math.min(roiMonths, 36), // Cap at 36 months for display
      complexity: 'complex',
      riskLevel: 'medium',
      considerations: [
        'Multi-layer structure for maximum tax efficiency',
        'Requires transfer pricing documentation',
        'Must maintain substance in each jurisdiction',
        'Annual compliance requirements in multiple jurisdictions',
        'Consider BEPS compliance and international tax rules',
        'Regular review needed for regulatory changes',
      ],
    };
  }

  /**
   * Determine if holding company structure makes sense
   */
  async shouldUseHoldingCompany(
    transactionAmount: number,
    projectedAnnualValue: number
  ): Promise<{
    shouldUse: boolean;
    breakEvenMonths: number;
    yearlySavings: number;
  }> {
    // Holding company makes sense if:
    // 1. Annual value > $100K
    // 2. Projected ROI < 24 months

    const holdingCompanySetupCost = 2500;
    const annualHoldingCost = 500;

    // Estimated tax savings at 20% rate difference
    const yearlySavings = projectedAnnualValue * 0.20;
    const breakEvenMonths =
      (holdingCompanySetupCost + annualHoldingCost) / (yearlySavings / 12);

    return {
      shouldUse: breakEvenMonths < 24,
      breakEvenMonths: Math.round(breakEvenMonths),
      yearlySavings: Math.round(yearlySavings),
    };
  }

  /**
   * Get entity types for a country
   */
  async getEntityTypesForCountry(country: string): Promise<EntityStructure[]> {
    try {
      // Check cache
      if (
        this.entityCache.has(country) &&
        !this.shouldRefreshCache()
      ) {
        return this.entityCache.get(country) || [];
      }

      const { data, error } = await this.supabase
        .from('entity_type_registry')
        .select('*')
        .eq('country_code', country)
        .eq('is_active', true)
        .order('tax_rate', { ascending: true });

      if (error || !data) {
        return [];
      }

      const entities: EntityStructure[] = data.map((e: any) => ({
        country: e.country_code,
        entityType: e.entity_type_name,
        taxRate: parseFloat(e.tax_rate),
        complianceCost: parseFloat(e.compliance_requirements ? JSON.stringify(e.compliance_requirements).length : 100),
        setupCost: parseFloat(e.setup_cost),
        annualCost: parseFloat(e.annual_cost),
        setupDays: e.setup_time_days,
        minShareholders: e.min_shareholders,
        maxShareholders: e.max_shareholders,
        foreignOwnershipAllowed: e.foreign_ownership_allowed,
      }));

      // Cache it
      this.entityCache.set(country, entities);

      return entities;
    } catch (error) {
      console.error(`Error fetching entity types for ${country}:`, error);
      return [];
    }
  }

  /**
   * Calculate cost vs benefit of entity structure
   */
  calculateStructureCostBenefit(
    structure: OptimalStructureRecommendation,
    projectedAnnualRevenue: number,
    years: number = 5
  ): {
    totalCostYears: number;
    totalBenefitYears: number;
    netBenefitYears: number;
    roi: number;
  } {
    const annualOperatingCost =
      structure.primaryEntity.annualCost +
      (structure.holdingEntity?.annualCost || 0) +
      (structure.spvEntity?.annualCost || 0);

    const totalOperatingCost = annualOperatingCost * years;
    const totalSetupCost = structure.estimatedTotalCost;
    const totalCost = totalSetupCost + totalOperatingCost;

    const totalBenefit = structure.estimatedAnnualSavings * years;
    const netBenefit = totalBenefit - totalCost;
    const roi = (netBenefit / totalCost) * 100;

    return {
      totalCostYears: totalCost,
      totalBenefitYears: totalBenefit,
      netBenefitYears: netBenefit,
      roi,
    };
  }

  /**
   * Create fallback direct structure recommendation
   */
  private async createDirectStructureRecommendation(
    country: string
  ): Promise<OptimalStructureRecommendation> {
    const entities = await this.getEntityTypesForCountry(country);

    return {
      recommendation: 'Direct Entity',
      primaryEntity: entities[0] || {
        country,
        entityType: 'Default',
        taxRate: 0.25,
        complianceCost: 1000,
        setupCost: 500,
        annualCost: 1000,
        setupDays: 5,
        minShareholders: 1,
        maxShareholders: 999,
        foreignOwnershipAllowed: true,
      },
      estimatedTotalCost: 500,
      estimatedAnnualSavings: 0,
      estimatedSetupDays: 5,
      roiMonths: 999,
      complexity: 'simple',
      riskLevel: 'low',
      considerations: ['Direct structure - no optimization'],
    };
  }

  /**
   * Check if cache should refresh
   */
  private shouldRefreshCache(): boolean {
    return Date.now() - this.lastCacheRefresh > this.cacheExpiry;
  }

  /**
   * Force refresh entity cache
   */
  async refreshEntityCache() {
    const { data, error } = await this.supabase
      .from('entity_type_registry')
      .select('*')
      .eq('is_active', true);

    if (!error && data) {
      this.entityCache.clear();
      const grouped: { [key: string]: EntityStructure[] } = {};

      data.forEach((e: any) => {
        const country = e.country_code;
        if (!grouped[country]) grouped[country] = [];

        grouped[country].push({
          country: e.country_code,
          entityType: e.entity_type_name,
          taxRate: parseFloat(e.tax_rate),
          complianceCost: parseFloat(e.compliance_cost || 100),
          setupCost: parseFloat(e.setup_cost),
          annualCost: parseFloat(e.annual_cost),
          setupDays: e.setup_time_days,
          minShareholders: e.min_shareholders,
          maxShareholders: e.max_shareholders,
          foreignOwnershipAllowed: e.foreign_ownership_allowed,
        });
      });

      Object.entries(grouped).forEach(([country, entities]) => {
        this.entityCache.set(country, entities);
      });

      this.lastCacheRefresh = Date.now();
    }
  }
}

export function initializeEntityOptimizer(
  supabaseUrl: string,
  supabaseKey: string
): EntityOptimizer {
  return new EntityOptimizer(supabaseUrl, supabaseKey);
}
