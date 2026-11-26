import { query, getPool, initializeDatabase } from '../src/lib/db';
import { createLogger } from '../src/lib/logger';
import { v4 as uuidv4 } from 'uuid';

const logger = createLogger('seed');

async function seed() {
  try {
    logger.info('Starting database seeding...');

    // Initialize database (creates tables)
    await initializeDatabase();

    // Seed sample metrics for 10 SaaS across 3 industries
    const tenantId = uuidv4();
    const industries = ['TECH', 'SAAS', 'ECOMM'];
    const countries = ['US', 'GB', 'CA'];

    for (let i = 0; i < 10; i++) {
      for (const industry of industries) {
        for (const country of countries) {
          const saasId = `saas-${i}-${industry}-${country}`;

          // Generate 30 days of metrics
          for (let day = 0; day < 30; day++) {
            const metricDate = new Date();
            metricDate.setDate(metricDate.getDate() - day);

            const dateStr = metricDate.toISOString().split('T')[0];

            const baseRevenue = 10000 + Math.random() * 90000;
            const variance = (Math.random() - 0.5) * 10000;

            await query(
              `INSERT INTO benchmarks_daily
               (tenant_id, saas_id, industry_code, country_code, metric_date,
                revenue_monthly, active_users, churn_rate, nps_score, conversion_rate,
                feature_adoption_rate, avg_response_time_ms, error_rate, uptime_percent,
                support_ticket_volume, avg_resolution_time_hours)
               VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $14, $15, $16)
               ON CONFLICT DO NOTHING`,
              [
                tenantId,
                saasId,
                industry,
                country,
                dateStr,
                baseRevenue + variance, // revenue_monthly
                1000 + Math.random() * 4000, // active_users
                2 + Math.random() * 5, // churn_rate
                30 + Math.random() * 50, // nps_score
                2 + Math.random() * 4, // conversion_rate
                50 + Math.random() * 50, // feature_adoption_rate
                100 + Math.random() * 400, // avg_response_time_ms
                0.1 + Math.random() * 1, // error_rate
                99 + Math.random() * 1, // uptime_percent
                20 + Math.random() * 60, // support_ticket_volume
                2 + Math.random() * 6  // avg_resolution_time_hours
              ]
            );
          }
        }
      }
    }

    logger.info('Generated 2700 metric records (10 SaaS × 3 industries × 3 countries × 30 days)');

    // Seed sample playbooks
    for (const industry of industries) {
      for (const country of countries) {
        const playbookCategories = ['growth', 'retention', 'efficiency'];

        for (const category of playbookCategories) {
          await query(
            `INSERT INTO playbooks
             (industry_code, country_code, title, description, playbook_category,
              success_metric, success_threshold, confidence_score, steps, resources_needed,
              estimated_time_hours, saas_count_using, success_rate)
             VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13)
             ON CONFLICT (industry_code, country_code, title) DO NOTHING`,
            [
              industry,
              country,
              `${category.charAt(0).toUpperCase() + category.slice(1)} Playbook for ${industry}`,
              `Proven strategy for ${category} in ${industry} market of ${country}`,
              category,
              category === 'growth' ? 'revenue_monthly' : category === 'retention' ? 'churn_rate' : 'support_ticket_volume',
              category === 'retention' ? -15 : 20,
              0.75 + Math.random() * 0.2,
              JSON.stringify([
                { order: 1, title: 'Phase 1', description: 'Setup', duration_days: 7, actions: ['Plan', 'Resource'] },
                { order: 2, title: 'Phase 2', description: 'Execute', duration_days: 14, actions: ['Build', 'Test'] },
                { order: 3, title: 'Phase 3', description: 'Measure', duration_days: 7, actions: ['Analyze', 'Report'] }
              ]),
              JSON.stringify(['Product Manager', 'Engineer', 'Designer']),
              100,
              Math.floor(Math.random() * 20),
              0.65 + Math.random() * 0.3
            ]
          );
        }
      }
    }

    logger.info('Generated 27 sample playbooks (3 industries × 3 countries × 3 categories)');

    logger.info('Database seeding completed successfully');
    process.exit(0);
  } catch (error) {
    logger.error('Seeding failed', error);
    process.exit(1);
  }
}

seed();
