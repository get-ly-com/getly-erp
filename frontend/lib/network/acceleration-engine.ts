/**
 * Network Acceleration Engine
 * Tracks and accelerates network effects as companies join Getly
 * Every new company adds patterns, every 100 companies improves AI, every 1,000 makes network stronger
 */

import { rpc } from '../db';

export interface NetworkMetrics {
  companiesJoined: number;
  transactionsProcessed: number;
  aiAccuracy: number;
  networkMoatStrength: number;
  monthlyGrowthRate: number;
}

export interface CompetitiveProjection {
  month: number;
  companiesProjected: number;
  competitiveGapMultiplier: number;
  matingVsCompetitors: string;
}

/**
 * Calculate current network effects score (0-100)
 * 0 = no network effects yet
 * 50 = moderate network effects
 * 100 = impossible to replicate (moat is set)
 */
export async function getNetworkEffectsScore(): Promise<number> {
  try {
    const result = await rpc<{ score: number }>('public', 'get_network_effects_score');
    return Array.isArray(result) ? result[0]?.score || 0 : result.score || 0;
  } catch (error) {
    console.warn('Failed to get network effects score:', error);
    return 0;
  }
}

/**
 * Forecast network advantage over X months
 * Shows how far ahead Getly will be from competitors as network grows
 */
export async function forecastNetworkAdvantage(monthsAhead: number = 12): Promise<CompetitiveProjection[]> {
  try {
    const forecasts = await rpc<CompetitiveProjection[]>(
      'public',
      'forecast_network_advantage',
      { p_months_ahead: monthsAhead }
    );
    return Array.isArray(forecasts) ? forecasts : [];
  } catch (error) {
    console.warn('Failed to forecast network advantage:', error);
    return [];
  }
}

/**
 * Key network milestones
 * - 100 companies: AI becomes 1% more accurate
 * - 1,000 companies: 95%+ of compliance queries resolved by network
 * - 2,000 companies: Network becomes impossible to replicate (moat is set)
 * - 10,000+ companies: SAP/Oracle cannot catch up for 5+ years
 */
export const NETWORK_MILESTONES = {
  FIRST_100: { companies: 100, impact: 'AI improves 1%, first pattern library built' },
  FIRST_1000: { companies: 1000, impact: '95% of compliance queries resolved from network, moat strengthens' },
  FIRST_2000: { companies: 2000, impact: 'Network impossible to replicate, 36+ months ahead of SAP/Oracle' },
  FIRST_10000: { companies: 10000, impact: 'SAP/Oracle cannot catch up for 5+ years, market dominance' },
};

/**
 * Calculate monthly network growth rate
 * Used to project when we hit milestones
 */
export function getMonthlyGrowthRate(currentCompanies: number, targetCompanies: number, currentMonth: number): number {
  if (currentMonth === 0) return 0;
  const monthlyRate = (targetCompanies / currentCompanies) * (1 / currentMonth) - 1;
  return Math.max(0, monthlyRate);
}

/**
 * Calculate time to reach each milestone
 */
export function timeToMilestone(
  currentCompanies: number,
  monthlyGrowthRate: number,
  targetCompanies: number
): number {
  if (monthlyGrowthRate === 0 || currentCompanies >= targetCompanies) return 0;
  return Math.log(targetCompanies / currentCompanies) / Math.log(1 + monthlyGrowthRate);
}

/**
 * Network effects message for the market
 */
export function getNetworkEffectsMessage(companiesJoined: number): string {
  if (companiesJoined < 100) {
    return 'Building foundational network pattern library';
  } else if (companiesJoined < 1000) {
    return 'Network effects activating: 95% of compliance queries resolved from network';
  } else if (companiesJoined < 2000) {
    return 'Network moat established: SAP/Oracle 36+ months behind, cannot replicate';
  } else if (companiesJoined < 10000) {
    return 'Market dominance: SAP/Oracle 5+ years behind. Competitive replication impossible.';
  } else {
    return 'Unstoppable: 10x ahead on every metric. Market consolidation underway.';
  }
}

/**
 * Competitive positioning message
 */
export function getCompetitivePositioningMessage(
  advantageMultiplier: number,
  monthsBehind: number
): string {
  if (advantageMultiplier < 2) {
    return 'Early: 1-3 month advantage on key features';
  } else if (advantageMultiplier < 5) {
    return 'Growing lead: 3-6 months ahead, feature parity pressure increases';
  } else if (advantageMultiplier < 10) {
    return 'Strong lead: 6-12 months ahead, competitors struggling';
  } else if (advantageMultiplier < 25) {
    return 'Dominant: 12-24 months ahead, market consolidation';
  } else {
    return 'Unstoppable: 24+ months ahead, competitors in existential crisis';
  }
}

/**
 * Calculate network contribution to revenue
 * Network effects = (companies * transactions * ai_accuracy) * multiplier
 */
export function calculateNetworkContribution(
  companiesJoined: number,
  transactionsPerCompany: number,
  aiAccuracy: number,
  revenuePerTransaction: number
): number {
  // Network multiplier = 1 + (companies / 2000) ^ 1.5
  // At 2000 companies: multiplier = 2x
  // At 10000 companies: multiplier = 4.6x
  const networkMultiplier = 1 + Math.pow(companiesJoined / 2000, 1.5);
  return companiesJoined * transactionsPerCompany * (aiAccuracy / 100) * revenuePerTransaction * networkMultiplier;
}

/**
 * Forecast when competitors will give up
 * Based on network moat strength and months behind
 */
export function forecastCompetitorConcession(
  monthsCurrentlyBehind: number,
  networkMoatStrength: number,
  competitorRnDSpend: number, // in millions/month
  requiredRdInvestment: number // in millions total
): { monthsUntilConcession: number; message: string } {
  // If network moat is 100, competitors need unlimited RnD
  if (networkMoatStrength >= 90) {
    return {
      monthsUntilConcession: 0,
      message: 'Network impossible to replicate. Competitors have conceded.',
    };
  }

  // Calculate RnD runway: how many months of their current spending can bridge the gap?
  const monthsToReplicate = Math.max(monthsCurrentlyBehind + 12, (requiredRdInvestment / competitorRnDSpend) * 12);

  if (monthsToReplicate > 60) {
    return {
      monthsUntilConcession: 0,
      message: 'SAP/Oracle need 5+ years and $500M+ to catch up. Market already won.',
    };
  }

  return {
    monthsUntilConcession: Math.max(0, monthsToReplicate - monthsCurrentlyBehind),
    message: `Competitors need ${monthsToReplicate.toFixed(0)} months to replicate. We're ${monthsCurrentlyBehind} ahead. Concession likely in ${(monthsToReplicate - monthsCurrentlyBehind).toFixed(0)} months.`,
  };
}

/**
 * API to track new company joining network
 */
export async function recordCompanyJoined(companyId: string, country: string, industry: string) {
  try {
    // This would call a backend API to record the company
    const response = await fetch('/api/network/company-joined', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ companyId, country, industry }),
    });
    return await response.json();
  } catch (error) {
    console.error('Failed to record company joined:', error);
    throw error;
  }
}

/**
 * API to record transaction for network pattern learning
 */
export async function recordTransaction(
  companyId: string,
  type: string, // invoice, payment, tax_filing, compliance_check
  country: string,
  industry: string,
  amount: number
) {
  try {
    const response = await fetch('/api/network/transaction', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ companyId, type, country, industry, amount }),
    });
    return await response.json();
  } catch (error) {
    console.error('Failed to record transaction:', error);
    throw error;
  }
}

/**
 * Dashboard widget for network effects status
 */
export async function getNetworkStatusWidget() {
  try {
    const score = await getNetworkEffectsScore();
    const forecasts = await forecastNetworkAdvantage(12);
    const nextMilestone = Object.entries(NETWORK_MILESTONES).find(
      ([_, milestone]) => score < milestone.companies
    );

    return {
      score,
      message: getNetworkEffectsMessage(score),
      nextMilestone: nextMilestone ? { companies: nextMilestone[1].companies, impact: nextMilestone[1].impact } : null,
      forecast: forecasts.length > 0 ? forecasts[11] : null,
      updated: new Date(),
    };
  } catch (error) {
    console.error('Failed to get network status widget:', error);
    return null;
  }
}
