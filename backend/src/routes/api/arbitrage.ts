import { Router, Request, Response } from 'express';
import { createClient } from '@supabase/supabase-js';
import { ArbitrageRouterEngine, initializeArbitrageRouter } from '../../lib/arbitrage/router-engine';
import { FxOptimizer, initializeFxOptimizer } from '../../lib/arbitrage/fx-optimizer';
import { EntityOptimizer, initializeEntityOptimizer } from '../../lib/arbitrage/entity-optimizer';

const router = Router();

// Initialize engines
const supabaseUrl = process.env.SUPABASE_URL || '';
const supabaseKey = process.env.SUPABASE_SERVICE_ROLE_KEY || '';

let routerEngine: ArbitrageRouterEngine | null = null;
let fxOptimizer: FxOptimizer | null = null;
let entityOptimizer: EntityOptimizer | null = null;

function getRouterEngine(): ArbitrageRouterEngine {
  if (!routerEngine) {
    routerEngine = initializeArbitrageRouter(supabaseUrl, supabaseKey);
  }
  return routerEngine;
}

function getFxOptimizer(): FxOptimizer {
  if (!fxOptimizer) {
    fxOptimizer = initializeFxOptimizer(supabaseUrl, supabaseKey);
  }
  return fxOptimizer;
}

function getEntityOptimizer(): EntityOptimizer {
  if (!entityOptimizer) {
    entityOptimizer = initializeEntityOptimizer(supabaseUrl, supabaseKey);
  }
  return entityOptimizer;
}

/**
 * POST /api/arbitrage/analyze-route
 * Analyze and calculate optimal route for a transaction
 */
router.post('/analyze-route', async (req: Request, res: Response) => {
  try {
    const startTime = performance.now();
    const engine = getRouterEngine();

    const {
      amount,
      sourceCountry,
      targetCountry,
      industry,
    } = req.body;

    if (!amount || !sourceCountry || !targetCountry) {
      return res.status(400).json({
        error: 'Missing required fields: amount, sourceCountry, targetCountry',
      });
    }

    const decision = await engine.calculateOptimalRoute({
      amount: parseFloat(amount),
      sourceCountry,
      targetCountry,
      industry: industry || null,
      timing: new Date(),
    });

    const executionTime = performance.now() - startTime;

    if (executionTime > 100) {
      console.warn(
        `Slow route calculation: ${executionTime.toFixed(2)}ms (should be <100ms)`
      );
    }

    return res.status(200).json({
      success: true,
      decision,
      executionTimeMs: executionTime.toFixed(2),
    });
  } catch (error) {
    console.error('Error analyzing route:', error);
    return res.status(500).json({
      error: error instanceof Error ? error.message : 'Unknown error',
    });
  }
});

/**
 * POST /api/arbitrage/apply-route
 * Apply routing decision to a transaction (auto-route)
 */
router.post('/apply-route', async (req: Request, res: Response) => {
  try {
    const engine = getRouterEngine();

    const {
      companyId,
      transactionId,
      amount,
      sourceCountry,
      targetCountry,
      industry,
    } = req.body;

    if (!companyId || !transactionId || !amount) {
      return res.status(400).json({
        error: 'Missing required fields: companyId, transactionId, amount',
      });
    }

    const result = await engine.autoRouteTransaction(
      companyId,
      transactionId,
      {
        amount: parseFloat(amount),
        sourceCountry,
        targetCountry,
        industry: industry || null,
      }
    );

    return res.status(200).json({
      success: result.success,
      routingId: result.routingId,
      decision: result.decision,
    });
  } catch (error) {
    console.error('Error applying route:', error);
    return res.status(500).json({
      error: error instanceof Error ? error.message : 'Unknown error',
    });
  }
});

/**
 * POST /api/arbitrage/batch-analyze
 * Analyze multiple transactions in batch
 */
router.post('/batch-analyze', async (req: Request, res: Response) => {
  try {
    const engine = getRouterEngine();
    const { transactions } = req.body;

    if (!Array.isArray(transactions) || transactions.length === 0) {
      return res.status(400).json({
        error: 'Invalid transactions array',
      });
    }

    const results = await engine.batchCalculateRoutes(
      transactions.map((t: any, index: number) => ({
        index,
        amount: parseFloat(t.amount),
        sourceCountry: t.sourceCountry,
        targetCountry: t.targetCountry,
        industry: t.industry || null,
      }))
    );

    return res.status(200).json({
      success: true,
      count: results.length,
      results,
    });
  } catch (error) {
    console.error('Error batch analyzing:', error);
    return res.status(500).json({
      error: error instanceof Error ? error.message : 'Unknown error',
    });
  }
});

/**
 * GET /api/arbitrage/history/:companyId
 * Get arbitrage routing history for a company
 */
router.get('/history/:companyId', async (req: Request, res: Response) => {
  try {
    const engine = getRouterEngine();
    const { companyId } = req.params;
    const { limit = 100, offset = 0 } = req.query;

    const history = await engine.getRoutingHistory(
      companyId,
      parseInt(limit as string),
      parseInt(offset as string)
    );

    return res.status(200).json({
      success: true,
      count: history.length,
      history,
    });
  } catch (error) {
    console.error('Error fetching history:', error);
    return res.status(500).json({
      error: error instanceof Error ? error.message : 'Unknown error',
    });
  }
});

/**
 * GET /api/arbitrage/summary/:companyId
 * Get dashboard summary for a company
 */
router.get('/summary/:companyId', async (req: Request, res: Response) => {
  try {
    const engine = getRouterEngine();
    const { companyId } = req.params;

    const summary = await engine.getDashboardSummary(companyId);

    return res.status(200).json({
      success: true,
      summary,
    });
  } catch (error) {
    console.error('Error fetching summary:', error);
    return res.status(500).json({
      error: error instanceof Error ? error.message : 'Unknown error',
    });
  }
});

/**
 * GET /api/arbitrage/top-routes
 * Get top performing arbitrage routes
 */
router.get('/top-routes', async (req: Request, res: Response) => {
  try {
    const engine = getRouterEngine();
    const { limit = 20 } = req.query;

    const routes = await engine.getTopRoutes(parseInt(limit as string));

    return res.status(200).json({
      success: true,
      count: routes.length,
      routes,
    });
  } catch (error) {
    console.error('Error fetching top routes:', error);
    return res.status(500).json({
      error: error instanceof Error ? error.message : 'Unknown error',
    });
  }
});

/**
 * POST /api/arbitrage/fx-forecast
 * Forecast FX arbitrage opportunities
 */
router.post('/fx-forecast', async (req: Request, res: Response) => {
  try {
    const optimizer = getFxOptimizer();
    const { currencyPair, days = 30 } = req.body;

    if (!currencyPair) {
      return res.status(400).json({
        error: 'Missing required field: currencyPair',
      });
    }

    const forecast = await optimizer.forecastFxOpportunities(days);
    const specific = forecast.find((f) => f.currencyPair === currencyPair);

    return res.status(200).json({
      success: true,
      currencyPair,
      forecast: specific,
      allOpportunities: forecast.slice(0, 10),
    });
  } catch (error) {
    console.error('Error forecasting FX:', error);
    return res.status(500).json({
      error: error instanceof Error ? error.message : 'Unknown error',
    });
  }
});

/**
 * POST /api/arbitrage/fx-routing
 * Get FX routing recommendation
 */
router.post('/fx-routing', async (req: Request, res: Response) => {
  try {
    const optimizer = getFxOptimizer();
    const { currencyPair, amount, sourceCountry, targetCountry } = req.body;

    if (!currencyPair) {
      return res.status(400).json({
        error: 'Missing required field: currencyPair',
      });
    }

    const decision = await optimizer.getFxRoutingDecision(
      currencyPair,
      amount || 0,
      sourceCountry || 'US',
      targetCountry || 'GB'
    );

    // Check for Dubai routing recommendation
    const dubaiRoute = optimizer.recommendDubaiRouting(
      currencyPair,
      amount || 0,
      sourceCountry || 'US',
      targetCountry || 'GB'
    );

    return res.status(200).json({
      success: true,
      routingDecision: decision,
      corridorRecommendations: {
        dubai: dubaiRoute,
      },
    });
  } catch (error) {
    console.error('Error getting FX routing:', error);
    return res.status(500).json({
      error: error instanceof Error ? error.message : 'Unknown error',
    });
  }
});

/**
 * POST /api/arbitrage/entity-structure
 * Recommend optimal entity structure
 */
router.post('/entity-structure', async (req: Request, res: Response) => {
  try {
    const optimizer = getEntityOptimizer();
    const {
      transactionAmount,
      sourceCountry,
      targetCountry,
      businessType,
      expectedAnnualRevenue = 1000000,
    } = req.body;

    if (!transactionAmount || !sourceCountry || !targetCountry) {
      return res.status(400).json({
        error:
          'Missing required fields: transactionAmount, sourceCountry, targetCountry',
      });
    }

    const recommendation = await optimizer.recommendOptimalStructure(
      parseFloat(transactionAmount),
      sourceCountry,
      targetCountry,
      businessType,
      parseFloat(expectedAnnualRevenue)
    );

    const costBenefit = optimizer.calculateStructureCostBenefit(
      recommendation,
      parseFloat(expectedAnnualRevenue),
      5
    );

    return res.status(200).json({
      success: true,
      recommendation,
      fiveYearAnalysis: costBenefit,
    });
  } catch (error) {
    console.error('Error recommending entity structure:', error);
    return res.status(500).json({
      error: error instanceof Error ? error.message : 'Unknown error',
    });
  }
});

/**
 * GET /api/arbitrage/entities/:country
 * Get available entity types for a country
 */
router.get('/entities/:country', async (req: Request, res: Response) => {
  try {
    const optimizer = getEntityOptimizer();
    const { country } = req.params;

    const entities = await optimizer.getEntityTypesForCountry(country);

    return res.status(200).json({
      success: true,
      country,
      count: entities.length,
      entities,
    });
  } catch (error) {
    console.error('Error fetching entities:', error);
    return res.status(500).json({
      error: error instanceof Error ? error.message : 'Unknown error',
    });
  }
});

/**
 * POST /api/arbitrage/check-holding-company
 * Determine if holding company structure makes sense
 */
router.post('/check-holding-company', async (req: Request, res: Response) => {
  try {
    const optimizer = getEntityOptimizer();
    const { transactionAmount, projectedAnnualValue } = req.body;

    if (!transactionAmount || !projectedAnnualValue) {
      return res.status(400).json({
        error:
          'Missing required fields: transactionAmount, projectedAnnualValue',
      });
    }

    const result = await optimizer.shouldUseHoldingCompany(
      parseFloat(transactionAmount),
      parseFloat(projectedAnnualValue)
    );

    return res.status(200).json({
      success: true,
      analysis: result,
    });
  } catch (error) {
    console.error('Error checking holding company:', error);
    return res.status(500).json({
      error: error instanceof Error ? error.message : 'Unknown error',
    });
  }
});

/**
 * POST /api/arbitrage/health
 * Health check for arbitrage system
 */
router.post('/health', async (req: Request, res: Response) => {
  try {
    const engine = getRouterEngine();
    const optimizer = getFxOptimizer();
    const entityOpt = getEntityOptimizer();

    // Test basic functionality
    await engine.getTopRoutes(1);

    return res.status(200).json({
      success: true,
      status: 'healthy',
      components: {
        routerEngine: 'ok',
        fxOptimizer: 'ok',
        entityOptimizer: 'ok',
      },
    });
  } catch (error) {
    console.error('Health check failed:', error);
    return res.status(503).json({
      success: false,
      status: 'unhealthy',
      error: error instanceof Error ? error.message : 'Unknown error',
    });
  }
});

export default router;
