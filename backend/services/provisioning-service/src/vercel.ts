import axios, { AxiosInstance } from 'axios';

const VERCEL_API_TOKEN = process.env.VERCEL_API_TOKEN;
const VERCEL_TEAM_ID = process.env.VERCEL_TEAM_ID;
const VERCEL_API_BASE = 'https://api.vercel.com';

interface VercelProjectParams {
  projectName: string;
  subdomain: string;
  tenantId: string;
  logger: any;
}

interface VercelDeploymentParams {
  vercelProjectId: string;
  tenantId: string;
  companyId: string;
  subdomain: string;
  logger: any;
}

class VercelClient {
  private client: AxiosInstance;
  private teamId: string;

  constructor() {
    if (!VERCEL_API_TOKEN) {
      throw new Error('VERCEL_API_TOKEN environment variable not set');
    }

    this.teamId = VERCEL_TEAM_ID || '';

    this.client = axios.create({
      baseURL: VERCEL_API_BASE,
      headers: {
        Authorization: `Bearer ${VERCEL_API_TOKEN}`,
        'Content-Type': 'application/json',
      },
    });
  }

  async createProject(projectName: string, params: Record<string, any> = {}): Promise<any> {
    try {
      const payload = {
        name: projectName,
        ...params,
        ...(this.teamId && { teamId: this.teamId }),
      };

      const { data } = await this.client.post('/v9/projects', payload);
      return data;
    } catch (error) {
      throw this.handleError(error, 'Failed to create Vercel project');
    }
  }

  async updateProjectEnv(projectId: string, envVars: Record<string, string>): Promise<void> {
    try {
      for (const [key, value] of Object.entries(envVars)) {
        await this.client.post(`/v9/projects/${projectId}/env`, {
          key,
          value,
          target: ['production', 'preview', 'development'],
        });
      }
    } catch (error) {
      throw this.handleError(error, 'Failed to update Vercel environment variables');
    }
  }

  async createDeployment(projectId: string, deploymentConfig: any): Promise<any> {
    try {
      const payload = {
        ...deploymentConfig,
        ...(this.teamId && { teamId: this.teamId }),
      };

      const { data } = await this.client.post(`/v13/deployments`, payload);
      return data;
    } catch (error) {
      throw this.handleError(error, 'Failed to create Vercel deployment');
    }
  }

  async getDeployment(deploymentId: string): Promise<any> {
    try {
      const { data } = await this.client.get(`/v13/deployments/${deploymentId}`);
      return data;
    } catch (error) {
      throw this.handleError(error, 'Failed to get Vercel deployment');
    }
  }

  async addDomain(projectId: string, domain: string): Promise<any> {
    try {
      const { data } = await this.client.post(`/v9/projects/${projectId}/domains`, {
        domain,
      });
      return data;
    } catch (error) {
      throw this.handleError(error, `Failed to add domain to Vercel project`);
    }
  }

  private handleError(error: any, message: string): Error {
    if (error.response) {
      return new Error(
        `${message}: ${error.response.status} ${JSON.stringify(error.response.data)}`
      );
    }
    return new Error(`${message}: ${error.message}`);
  }
}

export async function createVercelProject(params: VercelProjectParams): Promise<any> {
  const { projectName, subdomain, tenantId, logger } = params;

  try {
    logger.info({ projectName, subdomain }, 'Creating Vercel project');

    const vercelClient = new VercelClient();
    const project = await vercelClient.createProject(projectName, {
      buildCommand: 'npm run build',
      outputDirectory: 'dist',
      rootDirectory: '.',
    });

    logger.info({ projectId: project.id }, 'Vercel project created');

    // Set environment variables
    const envVars = {
      TENANT_ID: tenantId,
      NEXT_PUBLIC_TENANT_ID: tenantId,
      NEXT_PUBLIC_SUPABASE_URL: process.env.SUPABASE_URL || '',
      NEXT_PUBLIC_SUPABASE_ANON_KEY: process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY || '',
      DATABASE_URL: process.env.DATABASE_URL || '',
      STRIPE_SECRET_KEY: process.env.STRIPE_SECRET_KEY || '',
      STRIPE_PUBLISHABLE_KEY: process.env.STRIPE_PUBLISHABLE_KEY || '',
      API_URL: `https://${subdomain}-api.railway.app`,
    };

    await vercelClient.updateProjectEnv(project.id, envVars);
    logger.info('Vercel environment variables configured');

    return project;
  } catch (error) {
    logger.error({ error }, 'Failed to create Vercel project');
    throw error;
  }
}

export async function deployToVercel(params: VercelDeploymentParams): Promise<any> {
  const { vercelProjectId, tenantId, companyId, subdomain, logger } = params;

  try {
    logger.info({ vercelProjectId }, 'Deploying to Vercel');

    const vercelClient = new VercelClient();

    // Create deployment
    const deployment = await vercelClient.createDeployment(vercelProjectId, {
      name: `${subdomain}-app`,
      env: {
        TENANT_ID: tenantId,
        COMPANY_ID: companyId,
      },
      gitSource: {
        type: 'github',
        repo: 'getly/multi-saas-frontend',
        ref: 'main',
      },
    });

    logger.info({ deploymentId: deployment.id, url: deployment.url }, 'Vercel deployment created');

    // Wait for deployment to complete (with timeout)
    let deploymentStatus = deployment;
    let attempts = 0;
    const maxAttempts = 60;

    while (
      (deploymentStatus.state === 'BUILDING' || deploymentStatus.state === 'QUEUED') &&
      attempts < maxAttempts
    ) {
      await new Promise((resolve) => setTimeout(resolve, 5000)); // Wait 5 seconds
      deploymentStatus = await vercelClient.getDeployment(deployment.id);
      attempts++;
      logger.debug({ state: deploymentStatus.state, attempts }, 'Waiting for deployment');
    }

    if (deploymentStatus.state !== 'READY') {
      throw new Error(
        `Deployment failed with state: ${deploymentStatus.state}. ${deploymentStatus.errorMessage || ''}`
      );
    }

    logger.info({ deploymentUrl: deploymentStatus.url }, 'Vercel deployment ready');

    return {
      id: deployment.id,
      url: deploymentStatus.url,
      state: deploymentStatus.state,
    };
  } catch (error) {
    logger.error({ error }, 'Failed to deploy to Vercel');
    throw error;
  }
}

export async function addVercelDomain(
  vercelProjectId: string,
  domain: string,
  logger: any
): Promise<any> {
  try {
    logger.info({ vercelProjectId, domain }, 'Adding domain to Vercel project');

    const vercelClient = new VercelClient();
    const result = await vercelClient.addDomain(vercelProjectId, domain);

    logger.info({ domain, result }, 'Domain added to Vercel');
    return result;
  } catch (error) {
    logger.error({ error }, 'Failed to add domain to Vercel');
    throw error;
  }
}
