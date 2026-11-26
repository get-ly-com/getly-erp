import { createClient } from '@supabase/supabase-js';

interface FxOpportunity {
  currencyPair: string;
  baseCurrency: string;
  quoteCurrency: string;
  spotRate: number;
  bidRate: number;
  askRate: number;
  spread: number;
  volatility: number;
  trend: string;
  optimalRoute: string;
  routeAdvantage: number;
  forecast7Day: number;
  forecastAdvantage: number;
  opportunityLevel: string;
  timestamp: Date;
}

interface FxRoutingDecision {
  currencyPair: string;
  recommendedRoute: string;
  currentSpread: number;
  timingRecommendation: string;
  estimatedAdvantage: number;
  riskLevel: string;
  holdingPeriod: number; // days
  expectedReturn: number; // %
}

export class FxOptimizer {
  private supabase: ReturnType<typeof createClient>;
  private fxCache: Map<string, FxOpportunity> = new Map();
  private cacheExpiry: number = 1 * 60 * 1000; // 1 minute for FX rates
  private lastCacheRefresh: number = 0;

  constructor(supabaseUrl: string, supabaseKey: string) {
    this.supabase = createClient(supabaseUrl, supabaseKey);
  }

  /**
   * Analyze FX opportunity for a currency pair
   */
  async analyzeFxOpportunity(
    currencyPair: string
  ): Promise<FxOpportunity | null> {
    try {
      // Check cache first
      if (this.fxCache.has(currencyPair) && !this.shouldRefreshCache()) {
        return this.fxCache.get(currencyPair) || null;
      }

      // Fetch from Supabase
      const { data, error } = await this.supabase
        .from('fx_arbitrage_data')
        .select('*')
        .eq('currency_pair', currencyPair)
        .order('rate_timestamp', { ascending: false })
        .limit(1);

      if (error || !data || data.length === 0) {
        return null;
      }

      const fxData = data[0];
      const opportunity: FxOpportunity = {
        currencyPair: fxData.currency_pair,
        baseCurrency: fxData.base_currency,
        quoteCurrency: fxData.quote_currency,
        spotRate: parseFloat(fxData.spot_rate),
        bidRate: parseFloat(fxData.bid_rate),
        askRate: parseFloat(fxData.ask_rate),
        spread: parseFloat(fxData.ask_rate) - parseFloat(fxData.bid_rate),
        volatility: parseFloat(fxData.volatility_pct),
        trend: fxData.trend,
        optimalRoute: fxData.optimal_route,
        routeAdvantage: parseFloat(fxData.route_advantage_pct),
        forecast7Day: parseFloat(fxData.forecast_7day),
        forecastAdvantage:
          ((parseFloat(fxData.forecast_7day) - parseFloat(fxData.spot_rate)) /
            parseFloat(fxData.spot_rate)) *
          100,
        opportunityLevel: this.determineOpportunityLevel(
          parseFloat(fxData.route_advantage_pct)
        ),
        timestamp: new Date(fxData.rate_timestamp),
      };

      // Cache it
      this.fxCache.set(currencyPair, opportunity);

      return opportunity;
    } catch (error) {
      console.error(`Error analyzing FX opportunity for ${currencyPair}:`, error);
      return null;
    }
  }

  /**
   * Get optimal routing decision for FX transaction
   */
  async getFxRoutingDecision(
    currencyPair: string,
    amount: number,
    sourceCountry: string,
    targetCountry: string
  ): Promise<FxRoutingDecision | null> {
    try {
      const opportunity = await this.analyzeFxOpportunity(currencyPair);

      if (!opportunity) {
        return null;
      }

      // Calculate timing recommendation based on forecast
      let timingRecommendation = 'immediate';
      if (opportunity.forecastAdvantage > 2) {
        timingRecommendation = 'wait_1_week';
      } else if (opportunity.forecastAdvantage > 5) {
        timingRecommendance = 'wait_2_weeks';
      } else if (opportunity.forecastAdvantage < -1) {
        timingRecommendation = 'immediate';
      }

      // Calculate holding period based on volatility
      const holdingPeriod = Math.min(
        30,
        Math.max(1, Math.round(100 / opportunity.volatility))
      );

      // Calculate expected return
      const expectedReturn =
        opportunity.routeAdvantage * (amount / 1000000); // Scaled by amount

      // Determine risk level
      let riskLevel = 'medium';
      if (opportunity.volatility > 3) {
        riskLevel = 'high';
      } else if (opportunity.volatility < 0.5) {
        riskLevel = 'low';
      }

      return {
        currencyPair: opportunity.currencyPair,
        recommendedRoute: opportunity.optimalRoute,
        currentSpread: opportunity.spread,
        timingRecommendation,
        estimatedAdvantage: opportunity.routeAdvantage,
        riskLevel,
        holdingPeriod,
        expectedReturn,
      };
    } catch (error) {
      console.error('Error getting FX routing decision:', error);
      return null;
    }
  }

  /**
   * Forecast FX opportunities for next N days
   */
  async forecastFxOpportunities(
    forecastDays: number = 30
  ): Promise<FxOpportunity[]> {
    try {
      const { data, error } = await this.supabase
        .from('fx_arbitrage_data')
        .select('*')
        .order('route_advantage_pct', { ascending: false });

      if (error || !data) {
        return [];
      }

      return data
        .map((fxData: any) => ({
          currencyPair: fxData.currency_pair,
          baseCurrency: fxData.base_currency,
          quoteCurrency: fxData.quote_currency,
          spotRate: parseFloat(fxData.spot_rate),
          bidRate: parseFloat(fxData.bid_rate),
          askRate: parseFloat(fxData.ask_rate),
          spread: parseFloat(fxData.ask_rate) - parseFloat(fxData.bid_rate),
          volatility: parseFloat(fxData.volatility_pct),
          trend: fxData.trend,
          optimalRoute: fxData.optimal_route,
          routeAdvantage: parseFloat(fxData.route_advantage_pct),
          forecast7Day: parseFloat(fxData.forecast_7day),
          forecastAdvantage:
            ((parseFloat(fxData.forecast_7day) - parseFloat(fxData.spot_rate)) /
              parseFloat(fxData.spot_rate)) *
            100,
          opportunityLevel: this.determineOpportunityLevel(
            parseFloat(fxData.route_advantage_pct)
          ),
          timestamp: new Date(fxData.rate_timestamp),
        }))
        .filter((opp: FxOpportunity) => opp.routeAdvantage > 0.5);
    } catch (error) {
      console.error('Error forecasting FX opportunities:', error);
      return [];
    }
  }

  /**
   * Calculate co-optimization: FX rate × tax rate × compliance cost
   */
  calculateCoOptimization(
    amount: number,
    spotRate: number,
    taxRate: number,
    complianceCost: number,
    timingAdvantage: number = 0
  ): number {
    // co-opt_score = spot_rate × (1 - tax_rate) × (1 - compliance_cost/amount) × timing_advantage
    const fxComponent = spotRate;
    const taxComponent = 1 - taxRate;
    const complianceComponent = 1 - complianceCost / amount;
    const timingComponent = 1 + timingAdvantage / 100;

    return (
      fxComponent *
      taxComponent *
      complianceComponent *
      timingComponent *
      amount
    );
  }

  /**
   * Recommend best routing through corridor
   * Dubai is optimal for EURUSD/GBPUSD (15% FX + 20% tax advantage)
   */
  recommendDubaiRouting(
    currencyPair: string,
    amount: number,
    sourceCountry: string,
    targetCountry: string
  ): {
    route: string;
    fxAdvantage: number;
    taxAdvantage: number;
    totalAdvantage: number;
    recommendationStrength: string;
  } | null {
    // Dubai is best for certain pairs
    const dubaiOptimalPairs = ['EURUSD', 'GBPUSD', 'AUDUSD', 'NZDUSD'];

    if (!dubaiOptimalPairs.includes(currencyPair)) {
      return null;
    }

    // UAE has 0% corporate tax in Free Zones
    const fxAdvantage = 15; // 15% FX arbitrage typical
    const taxAdvantage = 20; // 20% vs typical Western tax rates
    const totalAdvantage = fxAdvantage + taxAdvantage;

    return {
      route: 'AE',
      fxAdvantage,
      taxAdvantage,
      totalAdvantage,
      recommendationStrength:
        totalAdvantage > 25 ? 'strong' : totalAdvantage > 15 ? 'moderate' : 'weak',
    };
  }

  /**
   * Singapore SG corridor for Asia-Pacific
   */
  recommendSingaporeRouting(
    currencyPair: string,
    amount: number
  ): {
    route: string;
    fxAdvantage: number;
    taxAdvantage: number;
    totalAdvantage: number;
  } | null {
    const sgOptimalPairs = [
      'USDSGD',
      'USDCNY',
      'USDINR',
      'USDHKD',
      'USDMYR',
    ];

    if (!sgOptimalPairs.includes(currencyPair)) {
      return null;
    }

    return {
      route: 'SG',
      fxAdvantage: 8,
      taxAdvantage: 12, // 17% corporate tax but partial exemptions
      totalAdvantage: 20,
    };
  }

  /**
   * Hong Kong HK corridor for China trade
   */
  recommendHongKongRouting(
    currencyPair: string
  ): {
    route: string;
    fxAdvantage: number;
    taxAdvantage: number;
    totalAdvantage: number;
  } | null {
    if (currencyPair !== 'USDCNY') {
      return null;
    }

    return {
      route: 'HK',
      fxAdvantage: 10,
      taxAdvantage: 14, // 16.5% corporate tax
      totalAdvantage: 24,
    };
  }

  /**
   * Determine opportunity level based on routing advantage
   */
  private determineOpportunityLevel(advantage: number): string {
    if (advantage > 3) return 'Excellent';
    if (advantage > 1.5) return 'Good';
    if (advantage > 0.5) return 'Acceptable';
    return 'Limited';
  }

  /**
   * Check if cache should be refreshed
   */
  private shouldRefreshCache(): boolean {
    return Date.now() - this.lastCacheRefresh > this.cacheExpiry;
  }

  /**
   * Force refresh FX cache
   */
  async refreshFxCache() {
    const { data, error } = await this.supabase
      .from('fx_arbitrage_data')
      .select('*')
      .order('rate_timestamp', { ascending: false });

    if (!error && data) {
      this.fxCache.clear();
      data.forEach((fxData: any) => {
        const opportunity: FxOpportunity = {
          currencyPair: fxData.currency_pair,
          baseCurrency: fxData.base_currency,
          quoteCurrency: fxData.quote_currency,
          spotRate: parseFloat(fxData.spot_rate),
          bidRate: parseFloat(fxData.bid_rate),
          askRate: parseFloat(fxData.ask_rate),
          spread: parseFloat(fxData.ask_rate) - parseFloat(fxData.bid_rate),
          volatility: parseFloat(fxData.volatility_pct),
          trend: fxData.trend,
          optimalRoute: fxData.optimal_route,
          routeAdvantage: parseFloat(fxData.route_advantage_pct),
          forecast7Day: parseFloat(fxData.forecast_7day),
          forecastAdvantage:
            ((parseFloat(fxData.forecast_7day) - parseFloat(fxData.spot_rate)) /
              parseFloat(fxData.spot_rate)) *
            100,
          opportunityLevel: this.determineOpportunityLevel(
            parseFloat(fxData.route_advantage_pct)
          ),
          timestamp: new Date(fxData.rate_timestamp),
        };
        this.fxCache.set(fxData.currency_pair, opportunity);
      });
      this.lastCacheRefresh = Date.now();
    }
  }
}

export function initializeFxOptimizer(
  supabaseUrl: string,
  supabaseKey: string
): FxOptimizer {
  return new FxOptimizer(supabaseUrl, supabaseKey);
}
