#!/usr/bin/env node

import { Command } from 'commander';
import { createSpinner } from 'ora';
import enquirer from 'enquirer';
import chalk from 'chalk';
import axios, { AxiosInstance } from 'axios';
import * as fs from 'fs/promises';
import * as path from 'path';
import { table } from 'table';

const program = new Command();

interface Config {
  apiKey?: string;
  apiUrl?: string;
  email?: string;
}

class GetlyClient {
  private client: AxiosInstance;
  private config: Config;

  constructor(config: Config) {
    this.config = config;
    this.client = axios.create({
      baseURL: config.apiUrl || 'https://api.get-ly.com',
      headers: {
        'Authorization': `Bearer ${config.apiKey}`,
        'Content-Type': 'application/json',
        'User-Agent': 'getly-cli/1.0.0'
      }
    });
  }

  async createSaas(options: any) {
    const response = await this.client.post('/api/v1/saas-generator/create', {
      industry: options.industry,
      industryCode: options.industryCode,
      countries: options.countries,
      customBrand: options.brand,
      domain: options.domain,
      template: options.template || 'standard',
      aiAgent: options.aiAgent !== false,
      automationLevel: options.automationLevel || 'standard'
    });
    return response.data;
  }

  async listSaas() {
    const response = await this.client.get('/api/v1/saas-generator/list');
    return response.data;
  }

  async getSaasStatus(saasId: string) {
    const response = await this.client.get(`/api/v1/saas-generator/status/${saasId}`);
    return response.data;
  }

  async getRevenueDashboard() {
    const response = await this.client.get('/api/v1/revenue-share/dashboard');
    return response.data;
  }
}

// Load config
async function loadConfig(): Promise<Config> {
  try {
    const configPath = path.join(process.env.HOME || process.env.USERPROFILE || '', '.getly', 'config.json');
    const data = await fs.readFile(configPath, 'utf-8');
    return JSON.parse(data);
  } catch {
    return {};
  }
}

// Save config
async function saveConfig(config: Config): Promise<void> {
  const configDir = path.join(process.env.HOME || process.env.USERPROFILE || '', '.getly');
  await fs.mkdir(configDir, { recursive: true });
  await fs.writeFile(
    path.join(configDir, 'config.json'),
    JSON.stringify(config, null, 2)
  );
}

// Industries list
const INDUSTRIES = [
  { name: 'Dentistry (IND_DENTISTRY)', value: { name: 'Dentistry', code: 'IND_DENTISTRY' } },
  { name: 'Plumbing (IND_PLUMBING)', value: { name: 'Plumbing', code: 'IND_PLUMBING' } },
  { name: 'Consulting (IND_CONSULTING)', value: { name: 'Consulting', code: 'IND_CONSULTING' } },
  { name: 'Accounting (IND_ACCOUNTING)', value: { name: 'Accounting', code: 'IND_ACCOUNTING' } },
  { name: 'E-commerce (IND_ECOMMERCE)', value: { name: 'E-commerce', code: 'IND_ECOMMERCE' } },
  { name: 'SaaS (IND_SAAS)', value: { name: 'SaaS', code: 'IND_SAAS' } },
  { name: 'Healthcare (IND_HEALTHCARE)', value: { name: 'Healthcare', code: 'IND_HEALTHCARE' } },
  { name: 'Education (IND_EDUCATION)', value: { name: 'Education', code: 'IND_EDUCATION' } },
  { name: 'View all 1,350 industries...', value: null }
];

const COUNTRIES = [
  'AE', 'SA', 'US', 'GB', 'CA', 'AU', 'IN', 'SG', 'DE', 'FR',
  'JP', 'BR', 'MX', 'ZA', 'NG', 'KE', 'ID', 'TH', 'PH', 'VN'
];

// Main commands
program
  .name('getly')
  .description('Create and manage SaaS instances on Getly in seconds')
  .version('1.0.0');

// getly new
program
  .command('new [name]')
  .alias('create')
  .description('Create a new SaaS instance')
  .option('-i, --industry <code>', 'Industry code')
  .option('-c, --countries <list>', 'Countries (comma-separated)')
  .option('-t, --template <type>', 'Template: minimal, standard, premium')
  .option('-b, --brand <name>', 'Brand name')
  .option('-d, --domain <domain>', 'Custom domain')
  .option('--no-ai', 'Disable AI co-pilot')
  .action(async (name, options) => {
    try {
      const config = await loadConfig();

      if (!config.apiKey) {
        console.log(chalk.yellow('\n🔑 First time setup - authenticate with Getly\n'));
        const authResult = await enquirer.prompt([
          {
            type: 'password',
            name: 'apiKey',
            message: 'Enter your Getly Developer API key (from https://get-ly.com/developer)'
          }
        ]);
        config.apiKey = authResult.apiKey;
        config.apiUrl = 'https://api.get-ly.com';
        await saveConfig(config);
        console.log(chalk.green('✅ Config saved!\n'));
      }

      const client = new GetlyClient(config);

      // Prompt for details if not provided
      let industry = options.industry;
      let countries = options.countries;
      let brand = options.brand || name;
      let domain = options.domain;
      let template = options.template || 'standard';

      if (!industry || !countries || !domain) {
        console.log(chalk.cyan('\n📋 SaaS Details\n'));

        if (!industry) {
          const industryResult = await enquirer.prompt([
            {
              type: 'select',
              name: 'industry',
              message: 'Select industry:',
              choices: INDUSTRIES
            }
          ]);
          industry = industryResult.industry?.code;

          if (!industry) {
            console.log(chalk.yellow('View all 1,350 industries at: https://get-ly.com/industries'));
            const customResult = await enquirer.prompt([
              {
                type: 'input',
                name: 'industry',
                message: 'Enter industry code (e.g., IND_DENTISTRY):'
              }
            ]);
            industry = customResult.industry;
          }
        }

        if (!countries) {
          const countryResult = await enquirer.prompt([
            {
              type: 'multiselect',
              name: 'countries',
              message: 'Select countries (space to select, enter to confirm):',
              choices: COUNTRIES,
              initial: ['US', 'GB']
            }
          ]);
          countries = countryResult.countries.join(',');
        }

        if (!brand) {
          const brandResult = await enquirer.prompt([
            {
              type: 'input',
              name: 'brand',
              message: 'Brand name (e.g., SmilePro):',
              default: name || 'MySaaS'
            }
          ]);
          brand = brandResult.brand;
        }

        if (!domain) {
          const domainResult = await enquirer.prompt([
            {
              type: 'input',
              name: 'domain',
              message: 'Domain (e.g., smilepro.app):',
              validate: (val) => /^[\w-]+(\.[\w-]+)+$/.test(val) ? true : 'Invalid domain'
            }
          ]);
          domain = domainResult.domain;
        }
      }

      // Show spinner
      const spinner = createSpinner(chalk.cyan('🚀 Creating your SaaS instance...\n')).start();

      const startTime = Date.now();
      const result = await client.createSaas({
        industry,
        industryCode: industry,
        countries: countries.split(','),
        brand,
        domain,
        template,
        aiAgent: options.ai !== false,
        automationLevel: 'standard'
      });

      const duration = ((Date.now() - startTime) / 1000).toFixed(1);
      spinner.succeed(chalk.green(`✅ SaaS created in ${duration}s\n`));

      // Show results
      console.log(chalk.cyan('📊 Your New SaaS:\n'));
      console.log(table([
        [chalk.bold('Property'), chalk.bold('Value')],
        ['SaaS ID', result.saasId],
        ['Brand', brand],
        ['Domain', `https://${domain}`],
        ['Countries', countries],
        ['Status', chalk.yellow(result.status)],
        ['API Key', result.apiKey ? result.apiKey.slice(0, 20) + '...' : 'pending'],
        ['Webhook Secret', result.webhookSecret ? '✓' : 'pending']
      ]));

      console.log(chalk.cyan('\n📈 Revenue Share:\n'));
      console.log(chalk.gray('  You earn 15% of all revenue generated by your SaaS'));
      console.log(chalk.gray('  View dashboard: https://get-ly.com/developer/revenue-share\n'));

      console.log(chalk.cyan('🔗 Next Steps:\n'));
      console.log(chalk.gray('  1. Dashboard will be ready at: https://' + domain + '/setup'));
      console.log(chalk.gray('  2. Configure your SaaS (branding, workflows, etc)'));
      console.log(chalk.gray('  3. Start accepting customers'));
      console.log(chalk.gray('  4. Watch revenue grow!\n'));

      console.log(chalk.green('💡 Tip: Use "getly status ' + result.saasId + '" to track progress\n'));

    } catch (error: any) {
      console.error(chalk.red('\n❌ Error creating SaaS:'));
      if (error.response?.data?.message) {
        console.error(chalk.red('   ' + error.response.data.message));
      } else {
        console.error(chalk.red('   ' + error.message));
      }
      process.exit(1);
    }
  });

// getly list
program
  .command('list')
  .alias('ls')
  .description('List your SaaS instances')
  .action(async () => {
    try {
      const config = await loadConfig();

      if (!config.apiKey) {
        console.error(chalk.red('❌ Not authenticated. Run "getly new" first.\n'));
        process.exit(1);
      }

      const client = new GetlyClient(config);
      const spinner = createSpinner('Fetching SaaS instances...').start();

      const saasInstances = await client.listSaas();
      spinner.succeed();

      if (!saasInstances || saasInstances.length === 0) {
        console.log(chalk.yellow('\n📭 No SaaS instances yet. Run "getly new" to create one.\n'));
        return;
      }

      console.log(chalk.cyan('\n📊 Your SaaS Instances:\n'));
      const data = saasInstances.map((saas: any) => [
        saas.brand_name,
        saas.domain,
        saas.industry_name,
        saas.countries.join(', '),
        chalk[saas.status === 'active' ? 'green' : 'yellow'](saas.status),
        new Date(saas.created_at).toLocaleDateString()
      ]);

      console.log(table([
        [chalk.bold('Brand'), chalk.bold('Domain'), chalk.bold('Industry'), chalk.bold('Countries'), chalk.bold('Status'), chalk.bold('Created')],
        ...data
      ]));

      console.log('\n');
    } catch (error: any) {
      console.error(chalk.red('❌ Error fetching SaaS instances:'));
      console.error(chalk.red('   ' + (error.response?.data?.message || error.message)));
      process.exit(1);
    }
  });

// getly status
program
  .command('status <saasId>')
  .description('Check SaaS instance status')
  .action(async (saasId) => {
    try {
      const config = await loadConfig();

      if (!config.apiKey) {
        console.error(chalk.red('❌ Not authenticated.\n'));
        process.exit(1);
      }

      const client = new GetlyClient(config);
      const spinner = createSpinner('Fetching status...').start();

      const status = await client.getSaasStatus(saasId);
      spinner.succeed();

      console.log(chalk.cyan('\n📊 SaaS Status:\n'));
      console.log(table([
        [chalk.bold('Property'), chalk.bold('Value')],
        ['ID', status.id],
        ['Brand', status.brand_name],
        ['Status', chalk[status.status === 'active' ? 'green' : 'yellow'](status.status)],
        ['Domain', status.vercel_deployment_url || 'pending'],
        ['Created', new Date(status.created_at).toLocaleString()],
        ...(status.ready_at ? [['Ready At', new Date(status.ready_at).toLocaleString()]] : [])
      ]));

      console.log('\n');
    } catch (error: any) {
      console.error(chalk.red('❌ Error:'));
      console.error(chalk.red('   ' + (error.response?.data?.message || error.message)));
      process.exit(1);
    }
  });

// getly revenue
program
  .command('revenue')
  .alias('earnings')
  .description('View your revenue dashboard')
  .action(async () => {
    try {
      const config = await loadConfig();

      if (!config.apiKey) {
        console.error(chalk.red('❌ Not authenticated.\n'));
        process.exit(1);
      }

      const client = new GetlyClient(config);
      const spinner = createSpinner('Fetching revenue data...').start();

      const dashboard = await client.getRevenueDashboard();
      spinner.succeed();

      console.log(chalk.cyan('\n💰 Revenue Dashboard:\n'));
      console.log(chalk.green(`  Total Earnings: $${(dashboard.totalEarnings / 100).toFixed(2)}\n`));

      console.log(chalk.cyan('  Monthly Breakdown:\n'));
      const monthData = dashboard.monthlyEarnings.map((month: any) => [
        month.month,
        `$${(month.amount / 100).toFixed(2)}`,
        `${month.saasCount} SaaS`
      ]);

      console.log(table([
        [chalk.bold('Month'), chalk.bold('Earnings'), chalk.bold('SaaS Count')],
        ...monthData
      ]));

      console.log('\n');
    } catch (error: any) {
      console.error(chalk.red('❌ Error:'));
      console.error(chalk.red('   ' + (error.response?.data?.message || error.message)));
      process.exit(1);
    }
  });

// getly logout
program
  .command('logout')
  .description('Clear authentication')
  .action(async () => {
    try {
      await saveConfig({});
      console.log(chalk.green('✅ Logged out.\n'));
    } catch (error) {
      console.error(chalk.red('❌ Error logging out.\n'));
      process.exit(1);
    }
  });

// Parse
program.parse(process.argv);

// Show help if no command
if (!process.argv.slice(2).length) {
  program.outputHelp();
}
