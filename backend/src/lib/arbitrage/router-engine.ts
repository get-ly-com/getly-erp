import { createClient } from '@supabase/supabase-js';

interface ArbitrageRoute {
  sourceCountry: string;
  destCountry: string;
  entityType: string;
  taxRate: number;
  complianceCost: number;
  regulatoryBurden: number;
  foreseenRisk: number;
  optimalScore: number;
}

interface TransactionDetails {
  amount: number;
  sourceCountry: string;
  targetCountry: string;
  industry?: string;
  timing?: Date;
  transactionType?: string;
}

interface RoutingDecision {
  optimalRoute: string;
  entityType: string;
  estimatedTaxSavings: number;
  estimatedComplianceSavings: number;
  estimatedFxAdvantage: number;
  estimatedEntityCost: number;
  totalEstimatedSavings: number;
  confidenceScore: number;
  setupCost: number;
  annualCost: number;
  roiMonths: number;
  executionTime: number;
}

interface BatchRoutingResult {
  transactionIndex: number;
  optimalRoute: string;
  totalSavings: number;
  success: boolean;
  errorMessage?: string;
}

export class ArbitrageRouterEngine {
  private supabase: ReturnType<typeof createClient>;
  private cachedRoutes: Map<string, ArbitrageRoute> = new Map();
  private cacheExpiry: number = 5 * 60 * 1000; // 5 minutes
  private lastCacheRefresh: number = 0;

  constructor(supabaseUrl: string, supabaseKey: string) {
    this.supabase = createClient(supabaseUrl, supabaseKey);
  }

  /**
   * Calculate optimal routing for a single transaction
   * <100ms performance requirement
   */
  async calculateOptimalRoute(
    transaction: TransactionDetails
  ): Promise<RoutingDecision> {
    const startTime = performance.now();

    try {
      // Call RPC function for optimal route calculation
      const { data, error } = await this.supabase.rpc(
        'calculate_optimal_route',
        {
          p_amount: transaction.amount,
          p_source_country: transaction.sourceCountry,
          p_target_country: transaction.targetCountry,
          p_industry: transaction.industry || null,
        },
        {
          count: 'exact',
        }
      );

      if (error) {
        throw new Error(`RPC Error: ${error.message}`);
      }

      if (!data || data.length === 0) {
        // Fallback to direct routing
        return this.createDirectRoutingFallback(transaction);
      }

      const route = data[0];

      return {
        optimalRoute: route.optimal_route,
        entityType: route.entity_type,
        estimatedTaxSavings: parseFloat(route.estimated_tax_savings || 0),
        estimatedComplianceSavings: parseFloat(
          route.estimated_compliance_savings || 0
        ),
        estimatedFxAdvantage: parseFloat(route.estimated_fx_advantage || 0),
        estimatedEntityCost: parseFloat(route.estimated_entity_cost || 0),
        totalEstimatedSavings: parseFloat(route.total_estimated_savings || 0),
        confidenceScore: parseFloat(route.confidence_score || 0.5),
        setupCost: parseFloat(route.setup_cost || 0),
        annualCost: parseFloat(route.annual_cost || 0),
        roiMonths: route.roi_months || 999,
        executionTime: performance.now() - startTime,
      };
    } catch (error) {
      console.error('Error calculating optimal route:', error);
      return this.createDirectRoutingFallback(transaction);
    }
  }

  /**
   * Auto-route a transaction and record the decision
   */
  async autoRouteTransaction(
    companyId: string,
    transactionId: string,
    transaction: TransactionDetails
  ): Promise<{ routingId: string; decision: RoutingDecision; success: boolean }> {
    try {
      // Calculate optimal route
      const decision = await this.calculateOptimalRoute(transaction);

      // Execute RPC to auto-route and record
      const { data, error } = await this.supabase.rpc('auto_route_transaction', {
        p_company_id: companyId,
        p_transaction_id: transactionId,
        p_amount: transaction.amount,
        p_source_country: transaction.sourceCountry,
        p_target_country: transaction.targetCountry,
        p_industry: transaction.industry || null,
      });

      if (error) {
        throw new Error(`Auto-routing failed: ${error.message}`);
      }

      if (!data || data.length === 0) {
        throw new Error('No routing result returned');
      }

      return {
        routingId: data[0].routing_id,
        decision,
        success: data[0].success,
      };
    } catch (error) {
      console.error('Error auto-routing transaction:', error);
      return {
        routingId: '',
        decision: await this.calculateOptimalRoute(transaction),
        success: false,
      };
    }
  }

  /**
   * Batch calculate routes for multiple transactions
   * Optimized for high-volume processing
   */
  async batchCalculateRoutes(
    transactions: (TransactionDetails & { index: number })[]
  ): Promise<BatchRoutingResult[]> {
    const startTime = performance.now();

    try {
      // Prepare batch data
      const batchData = transactions.map((t) => ({
        index: t.index,
        amount: t.amount,
        source_country: t.sourceCountry,
        target_country: t.targetCountry,
        industry: t.industry || null,
      }));

      // Call batch RPC function
      const { data, error } = await this.supabase.rpc(
        'batch_calculate_routes',
        {
          p_transactions: JSON.stringify(batchData),
        }
      );

      if (error) {
        console.error('Batch calculation error:', error);
        // Fallback to individual calculations
        return Promise.all(
          transactions.map(async (t) => {
            const decision = await this.calculateOptimalRoute(t);
            return {
              transactionIndex: t.index,
              optimalRoute: decision.optimalRoute,
              totalSavings: decision.totalEstimatedSavings,
              success: true,
            };
          })
        );
      }

      return data.map(
        (result: {
          transaction_index: number;
          optimal_route: string;
          total_savings: number;
          success: boolean;
          error_message: string;
        }) => ({
          transactionIndex: result.transaction_index,
          optimalRoute: result.optimal_route,
          totalSavings: parseFloat(result.total_savings || 0),
          success: result.success,
          errorMessage: result.error_message,
        })
      );
    } catch (error) {
      console.error('Batch routing error:', error);
      throw error;
    }
  }

  /**
   * Get arbitrage routing history for a company
   */
  async getRoutingHistory(
    companyId: string,
    limit: number = 100,
    offset: number = 0
  ) {
    try {
      const { data, error } = await this.supabase.rpc(
        'get_arbitrage_history',
        {
          p_company_id: companyId,
          p_limit: limit,
          p_offset: offset,
        }
      );

      if (error) {
        throw new Error(`Failed to fetch history: ${error.message}`);
      }

      return data || [];
    } catch (error) {
      console.error('Error fetching routing history:', error);
      return [];
    }
  }

  /**
   * Get dashboard summary for a company
   */
  async getDashboardSummary(companyId: string) {
    try {
      const { data, error } = await this.supabase.rpc(
        'get_arbitrage_dashboard_summary',
        {
          p_company_id: companyId,
        }
      );

      if (error) {
        throw new Error(`Failed to fetch summary: ${error.message}`);
      }

      if (!data || data.length === 0) {
        return {
          totalTransactionsRouted: 0,
          totalSavingsGenerated: 0,
          avgSavingsPerTransaction: 0,
          getlyRevenueTotal: 0,
          topRoutingCountry: null,
          topSavingsOpportunity: 0,
          confidenceScoreAvg: 0,
        };
      }

      const result = data[0];
      return {
        totalTransactionsRouted: result.total_transactions_routed || 0,
        totalSavingsGenerated: parseFloat(result.total_savings_generated || 0),
        avgSavingsPerTransaction: parseFloat(
          result.avg_savings_per_transaction || 0
        ),
        getlyRevenueTotal: parseFloat(result.getly_revenue_total || 0),
        topRoutingCountry: result.top_routing_country,
        topSavingsOpportunity: parseFloat(
          result.top_savings_opportunity || 0
        ),
        confidenceScoreAvg: parseFloat(result.confidence_score_avg || 0),
      };
    } catch (error) {
      console.error('Error fetching dashboard summary:', error);
      return {
        totalTransactionsRouted: 0,
        totalSavingsGenerated: 0,
        avgSavingsPerTransaction: 0,
        getlyRevenueTotal: 0,
        topRoutingCountry: null,
        topSavingsOpportunity: 0,
        confidenceScoreAvg: 0,
      };
    }
  }

  /**
   * Get top arbitrage routes
   */
  async getTopRoutes(limit: number = 20) {
    try {
      const { data, error } = await this.supabase.rpc(
        'get_top_arbitrage_routes',
        {
          p_limit: limit,
        }
      );

      if (error) {
        throw new Error(`Failed to fetch top routes: ${error.message}`);
      }

      return data || [];
    } catch (error) {
      console.error('Error fetching top routes:', error);
      return [];
    }
  }

  /**
   * Forecast FX arbitrage opportunities
   */
  async forecastFxArbitrage(currencyPair: string, forecastDays: number = 30) {
    try {
      const { data, error } = await this.supabase.rpc(
        'forecast_fx_arbitrage',
        {
          p_currency_pair: currencyPair,
          p_forecast_days: forecastDays,
        }
      );

      if (error) {
        throw new Error(`Failed to forecast FX: ${error.message}`);
      }

      return data?.[0] || null;
    } catch (error) {
      console.error('Error forecasting FX arbitrage:', error);
      return null;
    }
  }

  /**
   * Direct routing fallback (no optimization)
   */
  private createDirectRoutingFallback(
    transaction: TransactionDetails
  ): RoutingDecision {
    return {
      optimalRoute: transaction.targetCountry,
      entityType: 'Direct',
      estimatedTaxSavings: 0,
      estimatedComplianceSavings: 0,
      estimatedFxAdvantage: 0,
      estimatedEntityCost: 0,
      totalEstimatedSavings: 0,
      confidenceScore: 0.3,
      setupCost: 0,
      annualCost: 0,
      roiMonths: 999,
      executionTime: 0,
    };
  }

  /**
   * Refresh route cache
   */
  async refreshRouteCache() {
    try {
      const { data, error } = await this.supabase
        .from('arbitrage_routes')
        .select('*')
        .eq('is_active', true);

      if (error) {
        throw error;
      }

      this.cachedRoutes.clear();
      data?.forEach((route: any) => {
        const key = `${route.source_country}-${route.destination_country}-${route.entity_type}`;
        this.cachedRoutes.set(key, {
          sourceCountry: route.source_country,
          destCountry: route.destination_country,
          entityType: route.entity_type,
          taxRate: route.tax_rate,
          complianceCost: route.compliance_cost,
          regulatoryBurden: route.regulatory_burden_score,
          foreseenRisk: route.foresee_risk,
          optimalScore: route.optimal_score,
        });
      });

      this.lastCacheRefresh = Date.now();
    } catch (error) {
      console.error('Error refreshing route cache:', error);
    }
  }

  /**
   * Check if cache needs refresh
   */
  private shouldRefreshCache(): boolean {
    return Date.now() - this.lastCacheRefresh > this.cacheExpiry;
  }
}

// Export singleton instance
let routerEngine: ArbitrageRouterEngine | null = null;

export function initializeArbitrageRouter(
  supabaseUrl: string,
  supabaseKey: string
): ArbitrageRouterEngine {
  if (!routerEngine) {
    routerEngine = new ArbitrageRouterEngine(supabaseUrl, supabaseKey);
  }
  return routerEngine;
}

export function getArbitrageRouter(): ArbitrageRouterEngine {
  if (!routerEngine) {
    throw new Error('ArbitrageRouterEngine not initialized');
  }
  return routerEngine;
}
