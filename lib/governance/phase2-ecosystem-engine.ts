import { createClient } from '@supabase/supabase-js';

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_KEY!
);

/**
 * Phase 2 Ecosystem Governance Engine
 * - Partner onboarding & management
 * - Real-time compliance scoring
 * - Cryptographic token generation & verification
 * - Supply chain network analysis
 * - Anonymous benchmarking & leaderboards
 */

export class EcosystemGovernanceEngine {
  /**
   * Onboard a new ecosystem partner
   */
  static async onboardPartner(
    tenantId: string,
    partnerId: string,
    partnerName: string,
    partnerType: 'supplier' | 'vendor' | 'customer' | 'partner',
    industryCode: string,
    countryCode: string,
    tier: 'standard' | 'premium' | 'critical' = 'standard'
  ) {
    const { data, error } = await supabase.rpc(
      'governance_ecosystem.rpc_onboard_ecosystem_partner',
      {
        p_tenant_id: tenantId,
        p_partner_id: partnerId,
        p_partner_name: partnerName,
        p_partner_type: partnerType,
        p_industry_code: industryCode,
        p_country_code: countryCode,
        p_governance_tier: tier,
      }
    );

    if (error) throw error;
    return data?.[0];
  }

  /**
   * Calculate or recalculate partner compliance score
   */
  static async calculateComplianceScore(partnerId: string) {
    const { data, error } = await supabase.rpc(
      'governance_ecosystem.rpc_calculate_partner_compliance_score',
      {
        p_partner_id: partnerId,
      }
    );

    if (error) throw error;
    return data?.[0];
  }

  /**
   * Get partner compliance score
   */
  static async getPartnerScore(partnerId: string) {
    const { data, error } = await supabase
      .from('governance_ecosystem.partner_compliance_scores')
      .select('*')
      .eq('partner_id', partnerId)
      .single();

    if (error) throw error;
    return data;
  }

  /**
   * Check if partner should be auto-blocked (non-compliant)
   */
  static async shouldAutoBlockPartner(partnerId: string): Promise<boolean> {
    const partner = await supabase
      .from('governance_ecosystem.ecosystem_partners')
      .select('min_compliance_threshold, auto_block_non_compliant')
      .eq('id', partnerId)
      .single();

    if (partner.error) throw partner.error;

    const score = await this.getPartnerScore(partnerId);
    return (
      partner.data?.auto_block_non_compliant &&
      score?.compliance_score < (partner.data?.min_compliance_threshold || 75)
    );
  }

  /**
   * Generate a compliance token for verification
   */
  static async generateComplianceToken(
    issuerTenantId: string,
    issuerName: string,
    tokenType: 'compliance_proof' | 'audit_ready' | 'certification' | 'benchmark',
    verificationTarget: string,
    verificationData: Record<string, any> = {},
    expiresInDays: number = 365
  ) {
    const { data, error } = await supabase.rpc(
      'governance_ecosystem.rpc_generate_compliance_token',
      {
        p_issuer_tenant_id: issuerTenantId,
        p_issuer_name: issuerName,
        p_token_type: tokenType,
        p_verification_target: verificationTarget,
        p_verification_data: verificationData,
        p_expires_in_days: expiresInDays,
      }
    );

    if (error) throw error;
    return data?.[0];
  }

  /**
   * Verify transaction with compliance token
   */
  static async verifyTransactionWithToken(
    transactionId: string,
    transactionType: string,
    tenantId: string,
    tokenId: string
  ) {
    const { data, error } = await supabase.rpc(
      'governance_ecosystem.rpc_verify_transaction_with_token',
      {
        p_transaction_id: transactionId,
        p_transaction_type: transactionType,
        p_tenant_id: tenantId,
        p_token_id: tokenId,
      }
    );

    if (error) throw error;
    return data?.[0];
  }

  /**
   * Get compliance leaderboard for ecosystem
   */
  static async getLeaderboard(
    tenantId: string,
    industryCode?: string,
    countryCode?: string,
    limit: number = 50
  ) {
    const { data, error } = await supabase.rpc(
      'governance_ecosystem.rpc_rank_ecosystem_by_compliance',
      {
        p_tenant_id: tenantId,
        p_industry_code: industryCode || null,
        p_country_code: countryCode || null,
        p_limit: limit,
      }
    );

    if (error) throw error;
    return data || [];
  }

  /**
   * Get industry benchmarks
   */
  static async getIndustryBenchmarks(
    industryCode: string,
    countryCode?: string
  ) {
    const { data, error } = await supabase.rpc(
      'governance_ecosystem.rpc_get_industry_benchmarks',
      {
        p_industry_code: industryCode,
        p_country_code: countryCode || null,
      }
    );

    if (error) throw error;
    return data?.[0];
  }

  /**
   * Add supply chain relationship
   */
  static async addSupplyChainRelationship(
    upstreamPartnerId: string,
    downstreamPartnerId: string,
    relationshipType: string,
    volumeAnnual?: number,
    criticalSupply: boolean = false
  ) {
    const { data, error } = await supabase
      .from('governance_ecosystem.supply_chain_network')
      .upsert({
        upstream_partner_id: upstreamPartnerId,
        downstream_partner_id: downstreamPartnerId,
        relationship_type: relationshipType,
        volume_annual: volumeAnnual,
        critical_supply: criticalSupply,
      })
      .select();

    if (error) throw error;
    return data?.[0];
  }

  /**
   * Get supply chain network for a partner
   */
  static async getSupplyChainNetwork(partnerId: string) {
    const { data, error } = await supabase
      .from('governance_ecosystem.supply_chain_network')
      .select('*')
      .or(`upstream_partner_id.eq.${partnerId},downstream_partner_id.eq.${partnerId}`);

    if (error) throw error;
    return data || [];
  }

  /**
   * Calculate supply chain risk score
   */
  static async calculateSupplyChainRisk(partnerId: string): Promise<number> {
    const network = await this.getSupplyChainNetwork(partnerId);
    if (network.length === 0) return 0;

    const avgRisk = network.reduce((sum, rel) => sum + (rel.supply_chain_risk_score || 0), 0) / network.length;
    return Math.min(100, avgRisk);
  }

  /**
   * Revoke a compliance token
   */
  static async revokeToken(tokenId: string) {
    const { data, error } = await supabase
      .from('governance_ecosystem.compliance_tokens')
      .update({ is_revoked: true, revoked_at: new Date() })
      .eq('id', tokenId)
      .select();

    if (error) throw error;
    return data?.[0];
  }

  /**
   * Get all partners for a tenant
   */
  static async getTenantPartners(
    tenantId: string,
    industryCode?: string,
    countryCode?: string,
    activeOnly: boolean = true
  ) {
    let query = supabase
      .from('governance_ecosystem.ecosystem_partners')
      .select(
        `
        *,
        partner_compliance_scores (
          compliance_score,
          rank_in_industry,
          violations_90days,
          percentile_in_industry
        )
      `
      )
      .eq('tenant_id', tenantId);

    if (activeOnly) {
      query = query.eq('is_active', true);
    }

    if (industryCode) {
      query = query.eq('industry_code', industryCode);
    }

    if (countryCode) {
      query = query.eq('country_code', countryCode);
    }

    const { data, error } = await query;

    if (error) throw error;
    return data || [];
  }

  /**
   * Process batch compliance score recalculation
   */
  static async recalculateBatchScores(partnerIds: string[]) {
    const results = [];
    for (const partnerId of partnerIds) {
      try {
        const score = await this.calculateComplianceScore(partnerId);
        results.push({ partnerId, success: true, score });
      } catch (error) {
        results.push({ partnerId, success: false, error });
      }
    }
    return results;
  }
}
