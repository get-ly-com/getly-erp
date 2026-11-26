import { createClient } from '@supabase/supabase-js';
import { v4 as uuidv4 } from 'uuid';
import { logger, createChildLogger } from './lib/logger';
import { createVercelProject, deployToVercel } from './vercel';
import { createRailwayService, deployToRailway } from './railway';
import { setupStripeConnect } from './stripe';
import { registerDomain, setupDNS, configureDomain } from './domain';

export interface ProvisioningRequest {
  companyId: string;
  companyName: string;
  email: string;
  subdomain: string;
  customDomain?: string;
  plan: 'starter' | 'professional' | 'enterprise';
  country: string;
  industry: string;
  userId: string;
}

export interface ProvisioningResult {
  success: boolean;
  tenantId: string;
  companyId: string;
  appUrl?: string;
  apiUrl?: string;
  adminUrl?: string;
  stripeAccountId?: string;
  domainStatus?: string;
  error?: string;
  timestamp: string;
}

const SUPABASE_URL = process.env.SUPABASE_URL;
const SUPABASE_SERVICE_KEY = process.env.SUPABASE_SERVICE_KEY;

export class ProvisioningService {
  private supabase;

  constructor() {
    if (!SUPABASE_URL || !SUPABASE_SERVICE_KEY) {
      throw new Error('Missing Supabase credentials');
    }
    this.supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_KEY);
  }

  async provision(request: ProvisioningRequest): Promise<ProvisioningResult> {
    const tenantId = uuidv4();
    const requestId = uuidv4();
    const childLogger = createChildLogger({
      tenantId,
      companyId: request.companyId,
      userId: request.userId,
      requestId,
      operation: 'provision',
    });

    try {
      childLogger.info({ request }, 'Starting provisioning process');

      // Step 1: Create tenant in database
      const tenantData = await this.createTenant(tenantId, request, childLogger);
      childLogger.info({ tenantData }, 'Tenant created');

      // Step 2: Create Vercel project
      const vercelProject = await createVercelProject({
        projectName: `${request.subdomain}-app`,
        subdomain: request.subdomain,
        tenantId,
        logger: childLogger,
      });
      childLogger.info({ vercelProject }, 'Vercel project created');

      // Step 3: Deploy to Vercel
      const vercelDeployment = await deployToVercel({
        vercelProjectId: vercelProject.id,
        tenantId,
        companyId: request.companyId,
        subdomain: request.subdomain,
        logger: childLogger,
      });
      childLogger.info({ vercelDeployment }, 'Deployed to Vercel');

      // Step 4: Create Railway service
      const railwayService = await createRailwayService({
        serviceName: `${request.subdomain}-api`,
        tenantId,
        companyId: request.companyId,
        logger: childLogger,
      });
      childLogger.info({ railwayService }, 'Railway service created');

      // Step 5: Deploy to Railway
      const railwayDeployment = await deployToRailway({
        railwayServiceId: railwayService.id,
        tenantId,
        companyId: request.companyId,
        logger: childLogger,
      });
      childLogger.info({ railwayDeployment }, 'Deployed to Railway');

      // Step 6: Setup Stripe Connect
      const stripeConnect = await setupStripeConnect({
        companyId: request.companyId,
        email: request.email,
        companyName: request.companyName,
        country: request.country,
        logger: childLogger,
      });
      childLogger.info({ stripeConnect }, 'Stripe Connect setup');

      // Step 7: Setup domain
      let domainResult;
      if (request.customDomain) {
        domainResult = await registerDomain({
          domain: request.customDomain,
          tenantId,
          email: request.email,
          logger: childLogger,
        });
        childLogger.info({ domainResult }, 'Domain registered');

        await setupDNS({
          domain: request.customDomain,
          vercelProjectId: vercelProject.id,
          railwayServiceId: railwayService.id,
          logger: childLogger,
        });
        childLogger.info('DNS records configured');

        await configureDomain({
          domain: request.customDomain,
          vercelProjectId: vercelProject.id,
          tenantId,
          logger: childLogger,
        });
        childLogger.info('Domain configured');
      }

      // Step 8: Store deployment info
      await this.storeDeploymentInfo(
        tenantId,
        {
          vercelProjectId: vercelProject.id,
          vercelDeploymentUrl: vercelDeployment.url,
          railwayServiceId: railwayService.id,
          railwayDeploymentUrl: railwayDeployment.url,
          stripeAccountId: stripeConnect.accountId,
          customDomain: request.customDomain,
        },
        childLogger
      );

      const result: ProvisioningResult = {
        success: true,
        tenantId,
        companyId: request.companyId,
        appUrl: request.customDomain || vercelDeployment.url,
        apiUrl: railwayDeployment.url,
        adminUrl: `${vercelDeployment.url}/admin`,
        stripeAccountId: stripeConnect.accountId,
        domainStatus: domainResult?.status || 'pending',
        timestamp: new Date().toISOString(),
      };

      childLogger.info(result, 'Provisioning completed successfully');
      return result;
    } catch (error) {
      const errorMessage = error instanceof Error ? error.message : 'Unknown error';
      childLogger.error({ error: errorMessage }, 'Provisioning failed');

      // Attempt cleanup
      await this.cleanupOnFailure(tenantId, childLogger).catch((cleanupError) => {
        childLogger.error({ cleanupError }, 'Cleanup failed');
      });

      return {
        success: false,
        tenantId,
        companyId: request.companyId,
        error: errorMessage,
        timestamp: new Date().toISOString(),
      };
    }
  }

  private async createTenant(
    tenantId: string,
    request: ProvisioningRequest,
    childLogger: any
  ): Promise<any> {
    try {
      const { data, error } = await this.supabase.from('tenants').insert({
        id: tenantId,
        company_id: request.companyId,
        company_name: request.companyName,
        subdomain: request.subdomain,
        custom_domain: request.customDomain || null,
        plan: request.plan,
        country: request.country,
        industry: request.industry,
        owner_email: request.email,
        created_at: new Date().toISOString(),
        updated_at: new Date().toISOString(),
        status: 'provisioning',
      });

      if (error) {
        throw new Error(`Failed to create tenant: ${error.message}`);
      }

      return data;
    } catch (error) {
      childLogger.error({ error }, 'Failed to create tenant');
      throw error;
    }
  }

  private async storeDeploymentInfo(
    tenantId: string,
    deploymentInfo: any,
    childLogger: any
  ): Promise<void> {
    try {
      const { error } = await this.supabase
        .from('tenants')
        .update({
          deployment_info: deploymentInfo,
          status: 'active',
          updated_at: new Date().toISOString(),
        })
        .eq('id', tenantId);

      if (error) {
        throw new Error(`Failed to store deployment info: ${error.message}`);
      }
    } catch (error) {
      childLogger.error({ error }, 'Failed to store deployment info');
      throw error;
    }
  }

  private async cleanupOnFailure(tenantId: string, childLogger: any): Promise<void> {
    try {
      // Update tenant status
      await this.supabase.from('tenants').update({ status: 'failed' }).eq('id', tenantId);

      // Log cleanup event
      childLogger.info('Cleanup completed');
    } catch (error) {
      childLogger.error({ error }, 'Cleanup error');
    }
  }

  async getProvisioningStatus(tenantId: string): Promise<any> {
    try {
      const { data, error } = await this.supabase.from('tenants').select('*').eq('id', tenantId);

      if (error) {
        throw new Error(`Failed to get status: ${error.message}`);
      }

      return data?.[0] || null;
    } catch (error) {
      logger.error({ error }, 'Failed to get provisioning status');
      throw error;
    }
  }

  async listProvisionedTenants(limit = 50, offset = 0): Promise<any[]> {
    try {
      const { data, error } = await this.supabase
        .from('tenants')
        .select('*')
        .order('created_at', { ascending: false })
        .range(offset, offset + limit - 1);

      if (error) {
        throw new Error(`Failed to list tenants: ${error.message}`);
      }

      return data || [];
    } catch (error) {
      logger.error({ error }, 'Failed to list provisioned tenants');
      throw error;
    }
  }
}

export default ProvisioningService;
