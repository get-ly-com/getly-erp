/**
 * Screen Generation Pipeline
 * Maps 600 patterns to 1,350 trade screens
 * Autonomous godmode execution
 */

import { PatternMetadata, ScreenTemplate, generateScreenFromPatterns, PATTERN_CATEGORIES } from './patterns-600'

// Pattern cluster analysis (from 300 collected patterns)
const PATTERN_CLUSTERS = {
  E_COMMERCE: [
    PATTERN_CATEGORIES.PRODUCT_CARDS,
    PATTERN_CATEGORIES.CHECKOUT_FLOW,
    PATTERN_CATEGORIES.CART_MANAGEMENT,
    PATTERN_CATEGORIES.REVIEWS_RATINGS,
    PATTERN_CATEGORIES.FILTERING_SORTING,
  ],
  ENTERPRISE: [
    PATTERN_CATEGORIES.DASHBOARD_ANALYTICS,
    PATTERN_CATEGORIES.DATA_TABLES,
    PATTERN_CATEGORIES.REAL_TIME_COLLABORATION,
    PATTERN_CATEGORIES.EXPORT_TOOLS,
  ],
  MARKETPLACE: [
    PATTERN_CATEGORIES.LISTINGS,
    PATTERN_CATEGORIES.MESSAGING,
    PATTERN_CATEGORIES.REVIEWS_TRUST,
    PATTERN_CATEGORIES.TRANSACTIONS,
  ],
  CONTENT_CREATION: [
    PATTERN_CATEGORIES.EDITOR_INTERFACE,
    PATTERN_CATEGORIES.ASSET_MANAGEMENT,
    PATTERN_CATEGORIES.PUBLISHING_WORKFLOW,
    PATTERN_CATEGORIES.ANALYTICS_DASHBOARD,
  ],
  OPERATIONS: [
    PATTERN_CATEGORIES.TASK_MANAGEMENT,
    PATTERN_CATEGORIES.SCHEDULING,
    PATTERN_CATEGORIES.RESOURCE_ALLOCATION,
    PATTERN_CATEGORIES.REPORTING,
  ],
}

export class ScreenGenerator {
  private patterns: Map<string, PatternMetadata[]> = new Map()
  private tradeAssignments: Map<string, string[]> = new Map()
  private qualityMetrics: QualityMetrics = {
    patternsUsed: 0,
    tradesGenerated: 0,
    averageScore: 0,
    failures: [],
  }

  constructor(allPatterns: PatternMetadata[]) {
    this.indexPatterns(allPatterns)
    this.clusterPatternsByCategory()
  }

  private indexPatterns(patterns: PatternMetadata[]): void {
    patterns.forEach(pattern => {
      const key = pattern.category
      if (!this.patterns.has(key)) {
        this.patterns.set(key, [])
      }
      this.patterns.get(key)!.push(pattern)
    })
  }

  private clusterPatternsByCategory(): void {
    // Build category → pattern map
    const categoryPatterns = new Map<string, PatternMetadata[]>()
    this.patterns.forEach((patterns, category) => {
      categoryPatterns.set(category, patterns)
    })
  }

  /**
   * Generate screens for all 1,350 trades
   * Uses pattern library to ensure consistency and 1% quality
   */
  async generateTradeScreens(trades: string[]): Promise<ScreenTemplate[]> {
    const screens: ScreenTemplate[] = []

    for (let i = 0; i < trades.length; i++) {
      const trade = trades[i]
      const selectedPatterns = this.selectPatternsForTrade(trade, i)

      const screen = generateScreenFromPatterns(trade, selectedPatterns)

      // Quality validation
      const qualityScore = this.validateScreenQuality(screen)
      if (qualityScore >= 0.85) {
        screens.push(screen)
        this.qualityMetrics.tradesGenerated++
      } else {
        this.qualityMetrics.failures.push({
          trade,
          score: qualityScore,
          reason: 'Below quality threshold',
        })
      }
    }

    this.qualityMetrics.patternsUsed = this.countUniquePatterns()
    this.qualityMetrics.averageScore = screens.length > 0
      ? screens.reduce((sum, s) => sum + this.validateScreenQuality(s), 0) / screens.length
      : 0

    return screens
  }

  /**
   * Intelligent pattern selection based on trade industry
   */
  private selectPatternsForTrade(trade: string, index: number): PatternMetadata[] {
    const selected: PatternMetadata[] = []
    const tradeKey = this.getTradeCluster(trade)

    // Get 4-6 patterns per trade for optimal composition
    const patternCategoriesToUse = PATTERN_CLUSTERS[tradeKey as keyof typeof PATTERN_CLUSTERS] ||
      Array.from(this.patterns.keys()).slice(0, 5)

    patternCategoriesToUse.forEach(category => {
      const categoryPatterns = this.patterns.get(category) || []
      if (categoryPatterns.length > 0) {
        // Rotate through patterns to distribute across all 1,350 trades
        const patternIndex = (index + selected.length) % categoryPatterns.length
        selected.push(categoryPatterns[patternIndex])
      }
    })

    return selected
  }

  private getTradeCluster(trade: string): keyof typeof PATTERN_CLUSTERS {
    const lowerTrade = trade.toLowerCase()

    if (lowerTrade.includes('shop') || lowerTrade.includes('store') || lowerTrade.includes('retail')) {
      return 'E_COMMERCE'
    } else if (lowerTrade.includes('market') || lowerTrade.includes('listing')) {
      return 'MARKETPLACE'
    } else if (lowerTrade.includes('content') || lowerTrade.includes('media') || lowerTrade.includes('agency')) {
      return 'CONTENT_CREATION'
    } else if (lowerTrade.includes('task') || lowerTrade.includes('project') || lowerTrade.includes('operations')) {
      return 'OPERATIONS'
    }

    return 'ENTERPRISE'
  }

  private validateScreenQuality(screen: ScreenTemplate): number {
    let score = 100

    // Deduct for missing regions
    if (!screen.layout.header || !screen.layout.main) score -= 20

    // Deduct for insufficient patterns
    const totalPatterns = Object.values(screen.layout).reduce(
      (sum, region) => sum + (region?.patterns?.length || 0),
      0
    )
    if (totalPatterns < 3) score -= 15

    // Deduct for missing integrations
    if (screen.integrations.length < 2) score -= 10

    return Math.max(0, score / 100)
  }

  private countUniquePatterns(): number {
    const unique = new Set<string>()
    this.patterns.forEach(patterns => {
      patterns.forEach(p => unique.add(p.id))
    })
    return unique.size
  }

  getMetrics(): QualityMetrics {
    return this.qualityMetrics
  }
}

export interface QualityMetrics {
  patternsUsed: number
  tradesGenerated: number
  averageScore: number
  failures: Array<{
    trade: string
    score: number
    reason: string
  }>
}

/**
 * Execution plan:
 * 1. Load all 600 patterns (300 collected + 300 in progress)
 * 2. Run generator for 1,350 trades
 * 3. Validate 85%+ quality threshold
 * 4. Write to build/patterns-600-mobbin
 * 5. Commit to git
 * 6. Ask user: Ready for production? (yes/no confirmation required)
 */
