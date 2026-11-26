import { query, queryOne } from './db';
import { createLogger } from './logger';
import { v4 as uuidv4 } from 'uuid';

const logger = createLogger('playbook-engine');

export interface PlaybookStep {
  order: number;
  title: string;
  description: string;
  duration_days: number;
  actions: string[];
}

export interface PlaybookTemplate {
  industryCode: string;
  countryCode: string;
  title: string;
  category: 'growth' | 'retention' | 'efficiency' | 'product';
  successMetric: string;
  successThreshold: number;
  steps: PlaybookStep[];
  resourcesNeeded: string[];
  estimatedTimeHours: number;
}

const playbookTemplates: { [key: string]: PlaybookTemplate[] } = {
  'growth': [
    {
      industryCode: 'TECH',
      countryCode: 'US',
      title: 'Product-Led Growth via Free Trial',
      category: 'growth',
      successMetric: 'active_users',
      successThreshold: 50,
      steps: [
        {
          order: 1,
          title: 'Optimize Onboarding',
          description: 'Reduce time-to-value to < 5 minutes',
          duration_days: 7,
          actions: ['Analyze current onboarding flow', 'Remove friction points', 'A/B test variations']
        },
        {
          order: 2,
          title: 'Setup Free Trial',
          description: 'Offer 30-day free trial with key features',
          duration_days: 3,
          actions: ['Configure trial period', 'Set up email reminders', 'Create trial landing page']
        },
        {
          order: 3,
          title: 'Create Self-Service Resources',
          description: 'Build help center and video tutorials',
          duration_days: 10,
          actions: ['Record 10 tutorial videos', 'Write 20 KB articles', 'Create template library']
        },
        {
          order: 4,
          title: 'Monitor Activation',
          description: 'Track adoption and identify dropoffs',
          duration_days: 5,
          actions: ['Set up cohort tracking', 'Create activation dashboard', 'Weekly reviews']
        }
      ],
      resourcesNeeded: ['Product team', 'Video producer', 'Technical writer'],
      estimatedTimeHours: 160
    }
  ],
  'retention': [
    {
      industryCode: 'SAAS',
      countryCode: 'US',
      title: 'Build Habit-Forming Features',
      category: 'retention',
      successMetric: 'churn_rate',
      successThreshold: -20,
      steps: [
        {
          order: 1,
          title: 'Identify Habit Loops',
          description: 'Find daily/weekly usage patterns',
          duration_days: 7,
          actions: ['Analyze user behavior data', 'Survey top users', 'Map engagement patterns']
        },
        {
          order: 2,
          title: 'Build Triggers',
          description: 'Create email/push notifications',
          duration_days: 5,
          actions: ['Design notification strategy', 'Set up automated triggers', 'Test messaging']
        },
        {
          order: 3,
          title: 'Create Streaks/Badges',
          description: 'Gamify regular usage',
          duration_days: 10,
          actions: ['Design badge system', 'Build streak counter', 'Create leaderboards']
        }
      ],
      resourcesNeeded: ['Product team', 'Designers', 'Backend engineers'],
      estimatedTimeHours: 120
    }
  ],
  'efficiency': [
    {
      industryCode: 'OPS',
      countryCode: 'US',
      title: 'Automate Support Workflows',
      category: 'efficiency',
      successMetric: 'support_ticket_volume',
      successThreshold: -30,
      steps: [
        {
          order: 1,
          title: 'Build FAQ Chatbot',
          description: 'Handle 50% of common questions',
          duration_days: 10,
          actions: ['Collect top 100 questions', 'Train chatbot model', 'Integrate with support']
        },
        {
          order: 2,
          title: 'Create Self-Service Tools',
          description: 'Let users solve problems themselves',
          duration_days: 7,
          actions: ['Analyze ticket categories', 'Build self-service tools', 'Add to knowledge base']
        }
      ],
      resourcesNeeded: ['Support team', 'AI/ML engineer', 'Product manager'],
      estimatedTimeHours: 80
    }
  ]
};

export async function generatePlaybooksFromSuccessPatterns(industryCode: string, countryCode: string): Promise<void> {
  try {
    logger.info(`Generating playbooks for ${industryCode}/${countryCode}`);

    // Get top performers
    const topPerformers = await query(
      `SELECT DISTINCT saas_id,
         AVG(revenue_monthly) as avg_revenue,
         AVG(active_users) as avg_users,
         AVG(nps_score) as avg_nps,
         MAX(metric_date) as latest_date
       FROM benchmarks_daily
       WHERE industry_code = $1 AND country_code = $2 AND metric_date >= CURRENT_DATE - INTERVAL '90 days'
       GROUP BY saas_id
       ORDER BY avg_nps DESC
       LIMIT 10`,
      [industryCode, countryCode]
    );

    if (topPerformers.length < 3) {
      logger.debug(`Not enough data to generate playbooks for ${industryCode}/${countryCode}`);
      return;
    }

    // Extract patterns from top performers
    const patterns = analyzePatterns(topPerformers);

    // Generate playbooks
    for (const pattern of patterns) {
      await createPlaybookFromPattern(industryCode, countryCode, pattern);
    }

    logger.info(`Generated ${patterns.length} playbooks for ${industryCode}/${countryCode}`);
  } catch (error) {
    logger.error(`Failed to generate playbooks for ${industryCode}/${countryCode}`, error);
  }
}

function analyzePatterns(performers: any[]): any[] {
  const patterns = [];

  // Look for common characteristics
  const avgNPS = performers.reduce((sum, p) => sum + p.avg_nps, 0) / performers.length;
  const highNPSPerformers = performers.filter(p => p.avg_nps > avgNPS + 10);

  if (highNPSPerformers.length > 0) {
    patterns.push({
      type: 'retention',
      description: 'High NPS Retention Strategy',
      successRate: 0.8,
      commonFeatures: ['customer_feedback', 'proactive_support', 'feature_requests']
    });
  }

  const avgRevenue = performers.reduce((sum, p) => sum + p.avg_revenue, 0) / performers.length;
  const highRevenuePerformers = performers.filter(p => p.avg_revenue > avgRevenue * 1.5);

  if (highRevenuePerformers.length > 0) {
    patterns.push({
      type: 'growth',
      description: 'Revenue Growth Acceleration',
      successRate: 0.75,
      commonFeatures: ['pricing_optimization', 'enterprise_features', 'sales_process']
    });
  }

  return patterns;
}

async function createPlaybookFromPattern(industryCode: string, countryCode: string, pattern: any): Promise<void> {
  const existingPlaybook = await queryOne(
    `SELECT id FROM playbooks
     WHERE industry_code = $1 AND country_code = $2 AND title = $3`,
    [industryCode, countryCode, pattern.description]
  );

  if (existingPlaybook) {
    return; // Skip if already exists
  }

  const steps = generateSteps(pattern.type);
  const resources = generateResources(pattern.type);

  await query(
    `INSERT INTO playbooks
     (industry_code, country_code, title, description, playbook_category, success_metric, success_threshold, confidence_score, steps, resources_needed, estimated_time_hours, saas_count_using, success_rate)
     VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13)`,
    [
      industryCode,
      countryCode,
      pattern.description,
      `Proven strategy used by top performers in ${industryCode}`,
      pattern.type,
      pattern.type === 'growth' ? 'revenue_monthly' : pattern.type === 'retention' ? 'churn_rate' : 'support_ticket_volume',
      pattern.type === 'retention' ? -15 : 20,
      pattern.successRate,
      JSON.stringify(steps),
      JSON.stringify(resources),
      100,
      0,
      pattern.successRate
    ]
  );
}

function generateSteps(playbookType: string): PlaybookStep[] {
  const stepTemplates: { [key: string]: PlaybookStep[] } = {
    'growth': [
      {
        order: 1,
        title: 'Define Growth Metric',
        description: 'Choose primary metric to optimize',
        duration_days: 3,
        actions: ['Review historical trends', 'Set baseline', 'Define success criteria']
      },
      {
        order: 2,
        title: 'Optimize Conversion Funnel',
        description: 'Improve signup to paying conversion',
        duration_days: 14,
        actions: ['Map user journey', 'Identify bottlenecks', 'Run A/B tests']
      },
      {
        order: 3,
        title: 'Launch Referral Program',
        description: 'Encourage user advocacy',
        duration_days: 10,
        actions: ['Design incentives', 'Build referral system', 'Promote to users']
      }
    ],
    'retention': [
      {
        order: 1,
        title: 'Measure Current Retention',
        description: 'Calculate cohort retention rates',
        duration_days: 5,
        actions: ['Analyze cohorts', 'Calculate churn', 'Identify at-risk users']
      },
      {
        order: 2,
        title: 'Improve Onboarding',
        description: 'Increase time-to-value',
        duration_days: 10,
        actions: ['Audit current flow', 'Simplify steps', 'Add guides']
      },
      {
        order: 3,
        title: 'Build Engagement Loops',
        description: 'Create habit-forming features',
        duration_days: 20,
        actions: ['Design daily value prop', 'Add notifications', 'Measure engagement']
      }
    ],
    'efficiency': [
      {
        order: 1,
        title: 'Process Audit',
        description: 'Map current workflows',
        duration_days: 5,
        actions: ['Document processes', 'Identify delays', 'Find automation opportunities']
      },
      {
        order: 2,
        title: 'Automate Routine Tasks',
        description: 'Build automation tools',
        duration_days: 15,
        actions: ['Prioritize tasks', 'Build automation', 'Train team']
      }
    ]
  };

  return stepTemplates[playbookType] || [];
}

function generateResources(playbookType: string): string[] {
  const resourceMap: { [key: string]: string[] } = {
    'growth': ['Product Manager', 'Growth Engineer', 'Designer', 'Data Analyst'],
    'retention': ['Product Manager', 'Full-stack Engineer', 'UX Designer', 'Customer Success'],
    'efficiency': ['Operations Manager', 'Automation Engineer', 'Business Analyst', 'Team Lead']
  };

  return resourceMap[playbookType] || [];
}

export async function getPlaybooksForIndustry(industryCode: string, countryCode: string, category?: string): Promise<any[]> {
  const categoryFilter = category ? ' AND playbook_category = $4' : '';
  const params = category ? [industryCode, countryCode, true, category] : [industryCode, countryCode, true];

  const playbooks = await query(
    `SELECT id, title, description, playbook_category as category, success_metric, success_threshold,
            confidence_score, success_rate, saas_count_using, view_count, upvote_count, implementation_count
     FROM playbooks
     WHERE industry_code = $1 AND country_code = $2 ${categoryFilter}
     ORDER BY upvote_count DESC, success_rate DESC`,
    params
  );

  return playbooks;
}

export async function recordPlaybookView(playbookId: string): Promise<void> {
  await query(
    `UPDATE playbooks SET view_count = view_count + 1 WHERE id = $1`,
    [playbookId]
  );
}

export async function recordPlaybookUpvote(playbookId: string): Promise<void> {
  await query(
    `UPDATE playbooks SET upvote_count = upvote_count + 1 WHERE id = $1`,
    [playbookId]
  );
}

export async function recordImplementation(playbookId: string, tenantId: string, saasId: string): Promise<string> {
  const result = await query(
    `INSERT INTO playbook_implementations
     (playbook_id, tenant_id, saas_id, status, progress_percent, start_date)
     VALUES ($1, $2, $3, 'planning', 0, CURRENT_DATE)
     RETURNING id`,
    [playbookId, tenantId, saasId]
  );

  // Update playbook stats
  await query(
    `UPDATE playbooks SET implementation_count = implementation_count + 1 WHERE id = $1`,
    [playbookId]
  );

  return result[0].id;
}
