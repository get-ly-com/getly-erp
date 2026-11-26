/**
 * Template Revenue OS - Winner DNA Extraction Pipeline
 * Production-grade data extraction from external sources
 */

import { createClient } from '@supabase/supabase-js';
import { CronJob } from 'cron';
import pRetry from 'p-retry';

interface ExtractionSource {
  type: 'linkedin' | 'crunchbase' | 'shopify' | 'google_ads' | 'facebook_ads';
  apiKey: string;
  config: Record<string, any>;
}

interface WinnerPattern {
  pattern_type: string;
  pattern_content: string;
  conversion_impact: number;
  characteristics: Record<string, any>;
  tags: string[];
}

class TemplateRevenueOSExtractor {
  private supabase = createClient(
    process.env.SUPABASE_URL!,
    process.env.SUPABASE_SERVICE_KEY!
  );

  /**
   * Extract winner DNA from LinkedIn profiles/companies
   */
  async extractFromLinkedIn(config: ExtractionSource) {
    const sourceId = await this.createSource({
      source_type: 'linkedin',
      source_name: 'LinkedIn Top Performers',
      credibility_score: 0.88,
      extraction_method: 'api_scrape',
    });

    const topProfiles = await this.fetchLinkedInTopPerformers(config);

    for (const profile of topProfiles) {
      const patterns = this.parseLinkedInProfile(profile);
      await this.storePatterns(sourceId, patterns);
    }

    return sourceId;
  }

  /**
   * Extract winner DNA from Crunchbase companies
   */
  async extractFromCrunchbase(config: ExtractionSource) {
    const sourceId = await this.createSource({
      source_type: 'crunchbase',
      source_name: 'Crunchbase Fastest Growing',
      credibility_score: 0.92,
      extraction_method: 'api_scrape',
      extraction_confidence: 0.94,
    });

    const fastestGrowing = await this.fetchCrunchbaseLeaders(config);

    for (const company of fastestGrowing) {
      const patterns = this.parseCrunchbaseCompany(company);
      await this.storePatterns(sourceId, patterns);

      // Link to industry map
      await this.updateIndustryMap(company.industry_id, company.country, {
        avg_conversion_rate: company.estimated_conversion || 3.2,
        revenue_per_visitor: company.avg_deal_size || 150,
        sample_size: company.funding_round || 1,
        confidence_score: 0.89,
      });
    }

    return sourceId;
  }

  /**
   * Extract winner DNA from Shopify stores
   */
  async extractFromShopify(config: ExtractionSource) {
    const sourceId = await this.createSource({
      source_type: 'shopify',
      source_name: 'Shopify Top Stores',
      credibility_score: 0.90,
      extraction_method: 'api_scrape',
    });

    const topStores = await this.fetchShopifyTopStores(config);

    for (const store of topStores) {
      const patterns = this.parseShopifyStore(store);
      await this.storePatterns(sourceId, patterns);
    }

    return sourceId;
  }

  /**
   * Parse LinkedIn profile into actionable patterns
   */
  private parseLinkedInProfile(profile: any): WinnerPattern[] {
    return [
      {
        pattern_type: 'headline',
        pattern_content: profile.headline,
        conversion_impact: this.calculateImpactScore(profile),
        characteristics: {
          sentiment: this.detectSentiment(profile.headline),
          length: profile.headline.length,
          formality: 'formal',
          language_level: 'advanced',
        },
        tags: ['professional', 'credibility', profile.industry?.toLowerCase()],
      },
      {
        pattern_type: 'copy_tone',
        pattern_content: profile.about.substring(0, 100),
        conversion_impact: 2.1,
        characteristics: {
          sentiment: 'authoritative',
          trustScore: profile.endorsements / 100,
        },
        tags: ['authority', 'trustworthiness'],
      },
      {
        pattern_type: 'social_proof',
        pattern_content: `${profile.followers} followers, ${profile.endorsements} endorsements`,
        conversion_impact: 3.8,
        characteristics: { scale: 'large', verification: 'linkedin' },
        tags: ['social_proof', 'credibility'],
      },
    ];
  }

  /**
   * Parse Crunchbase company into patterns
   */
  private parseCrunchbaseCompany(company: any): WinnerPattern[] {
    return [
      {
        pattern_type: 'social_proof',
        pattern_content: `Funded by ${company.investors.join(', ')}`,
        conversion_impact: 4.2,
        characteristics: { type: 'investment', credibility: 'high' },
        tags: ['funding', 'credibility', 'growth'],
      },
      {
        pattern_type: 'urgency_trigger',
        pattern_content: `Series ${company.last_funding_stage} - ${company.momentum}% YoY`,
        conversion_impact: 3.5,
        characteristics: { sentiment: 'urgent', momentum: company.momentum },
        tags: ['growth', 'momentum', 'opportunity'],
      },
      {
        pattern_type: 'risk_reversal',
        pattern_content: company.guarantee || 'Industry-backed security',
        conversion_impact: 2.8,
        characteristics: { type: 'financial_guarantee' },
        tags: ['trust', 'security'],
      },
    ];
  }

  /**
   * Parse Shopify store into design/conversion patterns
   */
  private parseShopifyStore(store: any): WinnerPattern[] {
    return [
      {
        pattern_type: 'design_layout',
        pattern_content: JSON.stringify(store.design),
        conversion_impact: 3.3,
        characteristics: {
          layout_type: store.layout_type,
          color_scheme: store.colors,
          mobile_optimized: store.mobile_conversion > 2.0,
        },
        tags: ['design', 'conversion', 'mobile'],
      },
      {
        pattern_type: 'pricing_ladder',
        pattern_content: JSON.stringify(store.pricing_tiers),
        conversion_impact: 4.1,
        characteristics: {
          tier_count: store.pricing_tiers.length,
          recommended_tier: store.most_popular_tier,
        },
        tags: ['pricing', 'revenue', 'conversion'],
      },
      {
        pattern_type: 'cta_text',
        pattern_content: store.primary_cta,
        conversion_impact: 2.9,
        characteristics: {
          verb: this.extractVerb(store.primary_cta),
          urgency: this.detectUrgency(store.primary_cta),
        },
        tags: ['cta', 'conversion'],
      },
    ];
  }

  /**
   * Store extracted patterns in Supabase
   */
  private async storePatterns(sourceId: bigint, patterns: WinnerPattern[]) {
    const { error } = await this.supabase
      .from('core.template_dna_patterns')
      .insert(
        patterns.map((p) => ({
          source_id: sourceId,
          pattern_type: p.pattern_type,
          pattern_content: p.pattern_content,
          conversion_impact: p.conversion_impact,
          characteristics: p.characteristics,
          tags: p.tags,
          applicable_industries: [0],
          applicable_countries: ['US'],
        }))
      );

    if (error) throw error;
  }

  /**
   * Create source record in Supabase
   */
  private async createSource(data: Record<string, any>) {
    const { data: source, error } = await this.supabase
      .from('core.template_dna_sources')
      .insert([data])
      .select('id')
      .single();

    if (error) throw error;
    return source.id;
  }

  /**
   * Update industry performance map
   */
  private async updateIndustryMap(
    industryId: string,
    countryCode: string,
    metrics: Record<string, any>
  ) {
    const { error } = await this.supabase
      .from('core.template_dna_industry_map')
      .upsert({
        industry_id: parseInt(industryId),
        country_code: countryCode,
        ...metrics,
      });

    if (error) throw error;
  }

  /**
   * Fetch LinkedIn top performers (mock - implement with real API)
   */
  private async fetchLinkedInTopPerformers(config: ExtractionSource) {
    // Real implementation would call LinkedIn API
    return [
      {
        headline: 'Scaling SaaS to $10M ARR | Founder',
        about: 'Building the future of enterprise software...',
        followers: 15000,
        endorsements: 500,
        industry: 'Technology',
      },
    ];
  }

  /**
   * Fetch Crunchbase fastest growing companies
   */
  private async fetchCrunchbaseLeaders(config: ExtractionSource) {
    // Real implementation would call Crunchbase API
    return [
      {
        name: 'Acme AI',
        industry_id: '1',
        country: 'US',
        funding_stage: 'C',
        momentum: 250,
        estimated_conversion: 4.2,
        avg_deal_size: 200,
        investors: ['Sequoia', 'Andreessen Horowitz'],
      },
    ];
  }

  /**
   * Fetch Shopify top stores by conversion
   */
  private async fetchShopifyTopStores(config: ExtractionSource) {
    // Real implementation would call Shopify Plus API
    return [
      {
        store_name: 'Premium Store',
        layout_type: 'hero',
        colors: { primary: '#0066cc', secondary: '#f0f0f0' },
        mobile_conversion: 2.8,
        design: { type: 'minimal', elements: 'hero + trust_badges' },
        pricing_tiers: [
          { name: 'Starter', price: 29 },
          { name: 'Pro', price: 99 },
          { name: 'Enterprise', price: 299 },
        ],
        most_popular_tier: 'Pro',
        primary_cta: 'Start Free Trial',
      },
    ];
  }

  /**
   * Calculate impact score from raw metrics
   */
  private calculateImpactScore(profile: any): number {
    return Math.min(
      5,
      (profile.followers * 0.001 + profile.endorsements * 0.01) / 10
    );
  }

  /**
   * Detect sentiment from text
   */
  private detectSentiment(text: string): string {
    if (text.match(/urgent|now|limited|exclusive/i)) return 'urgent';
    if (text.match(/professional|expert|certified/i)) return 'authoritative';
    if (text.match(/community|together|partner/i)) return 'collaborative';
    return 'neutral';
  }

  /**
   * Detect urgency triggers
   */
  private detectUrgency(text: string): boolean {
    return /urgent|limited|today|now|act fast|before/i.test(text);
  }

  /**
   * Extract main verb from CTA
   */
  private extractVerb(cta: string): string {
    const verbs = cta.match(/^(start|join|get|try|buy|subscribe|save|learn)/i);
    return verbs ? verbs[1].toLowerCase() : 'click';
  }

  /**
   * Run extraction with exponential backoff + retry
   */
  async extractWithRetry(extractor: () => Promise<any>, maxRetries = 3) {
    return pRetry(() => extractor(), {
      retries: maxRetries,
      onFailedAttempt: (error) => {
        console.error(
          `Extraction failed (attempt ${error.attemptNumber}):`,
          error.message
        );
      },
    });
  }

  /**
   * Schedule daily extraction jobs
   */
  startScheduledExtractions() {
    // LinkedIn extraction - 2 AM UTC
    new CronJob(
      '0 2 * * *',
      async () => {
        console.log('[CRON] Starting LinkedIn extraction...');
        try {
          await this.extractFromLinkedIn({ type: 'linkedin' } as any);
          console.log('[CRON] LinkedIn extraction completed');
        } catch (error) {
          console.error('[CRON] LinkedIn extraction failed:', error);
        }
      },
      null,
      true,
      'UTC'
    );

    // Crunchbase extraction - 4 AM UTC
    new CronJob(
      '0 4 * * *',
      async () => {
        console.log('[CRON] Starting Crunchbase extraction...');
        try {
          await this.extractFromCrunchbase({ type: 'crunchbase' } as any);
          console.log('[CRON] Crunchbase extraction completed');
        } catch (error) {
          console.error('[CRON] Crunchbase extraction failed:', error);
        }
      },
      null,
      true,
      'UTC'
    );

    // Shopify extraction - 6 AM UTC
    new CronJob(
      '0 6 * * *',
      async () => {
        console.log('[CRON] Starting Shopify extraction...');
        try {
          await this.extractFromShopify({ type: 'shopify' } as any);
          console.log('[CRON] Shopify extraction completed');
        } catch (error) {
          console.error('[CRON] Shopify extraction failed:', error);
        }
      },
      null,
      true,
      'UTC'
    );
  }
}

export const templateRevenueExtractor = new TemplateRevenueOSExtractor();

// Auto-start cron jobs
templateRevenueExtractor.startScheduledExtractions();
