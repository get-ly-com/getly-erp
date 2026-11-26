import axios, { AxiosInstance } from 'axios';

const RAILWAY_API_TOKEN = process.env.RAILWAY_API_TOKEN;
const RAILWAY_API_BASE = 'https://api.railway.app';
const RAILWAY_PROJECT_ID = process.env.RAILWAY_PROJECT_ID;

interface RailwayServiceParams {
  serviceName: string;
  tenantId: string;
  companyId: string;
  logger: any;
}

interface RailwayDeploymentParams {
  railwayServiceId: string;
  tenantId: string;
  companyId: string;
  logger: any;
}

class RailwayClient {
  private client: AxiosInstance;
  private projectId: string;

  constructor() {
    if (!RAILWAY_API_TOKEN) {
      throw new Error('RAILWAY_API_TOKEN environment variable not set');
    }

    if (!RAILWAY_PROJECT_ID) {
      throw new Error('RAILWAY_PROJECT_ID environment variable not set');
    }

    this.projectId = RAILWAY_PROJECT_ID;

    this.client = axios.create({
      baseURL: RAILWAY_API_BASE,
      headers: {
        Authorization: `Bearer ${RAILWAY_API_TOKEN}`,
        'Content-Type': 'application/json',
      },
    });
  }

  async createService(serviceName: string, source: string): Promise<any> {
    try {
      const query = `
        mutation {
          serviceCreate(input: {
            projectId: "${this.projectId}"
            name: "${serviceName}"
            source: "${source}"
          }) {
            id
            name
            createdAt
          }
        }
      `;

      const { data } = await this.client.post('/graphql', { query });

      if (data.errors) {
        throw new Error(`GraphQL error: ${data.errors[0].message}`);
      }

      return data.data.serviceCreate;
    } catch (error) {
      throw this.handleError(error, 'Failed to create Railway service');
    }
  }

  async setEnvironmentVariables(
    serviceId: string,
    variables: Record<string, string>
  ): Promise<void> {
    try {
      const varsString = Object.entries(variables)
        .map(([key, value]) => `${key}=${value}`)
        .join('\\n');

      const query = `
        mutation {
          variableUpsert(input: {
            projectId: "${this.projectId}"
            environmentId: "production"
            serviceId: "${serviceId}"
            variables: "${varsString}"
          }) {
            id
          }
        }
      `;

      const { data } = await this.client.post('/graphql', { query });

      if (data.errors) {
        throw new Error(`GraphQL error: ${data.errors[0].message}`);
      }
    } catch (error) {
      throw this.handleError(error, 'Failed to set environment variables');
    }
  }

  async deployService(serviceId: string): Promise<any> {
    try {
      const query = `
        mutation {
          deploymentCreate(input: {
            projectId: "${this.projectId}"
            serviceId: "${serviceId}"
            source: {
              type: "github"
              repo: "getly/multi-saas-backend"
              branch: "main"
            }
          }) {
            id
            status
            url
            createdAt
          }
        }
      `;

      const { data } = await this.client.post('/graphql', { query });

      if (data.errors) {
        throw new Error(`GraphQL error: ${data.errors[0].message}`);
      }

      return data.data.deploymentCreate;
    } catch (error) {
      throw this.handleError(error, 'Failed to deploy service');
    }
  }

  async getDeploymentStatus(deploymentId: string): Promise<any> {
    try {
      const query = `
        query {
          deployment(id: "${deploymentId}") {
            id
            status
            url
            createdAt
            updatedAt
          }
        }
      `;

      const { data } = await this.client.post('/graphql', { query });

      if (data.errors) {
        throw new Error(`GraphQL error: ${data.errors[0].message}`);
      }

      return data.data.deployment;
    } catch (error) {
      throw this.handleError(error, 'Failed to get deployment status');
    }
  }

  async configureHealthCheck(serviceId: string, healthCheckPath: string): Promise<void> {
    try {
      const query = `
        mutation {
          serviceUpdate(input: {
            id: "${serviceId}"
            healthcheckPath: "${healthCheckPath}"
            healthcheckTimeout: 300
          }) {
            id
          }
        }
      `;

      const { data } = await this.client.post('/graphql', { query });

      if (data.errors) {
        throw new Error(`GraphQL error: ${data.errors[0].message}`);
      }
    } catch (error) {
      throw this.handleError(error, 'Failed to configure health check');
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

export async function createRailwayService(params: RailwayServiceParams): Promise<any> {
  const { serviceName, tenantId, companyId, logger } = params;

  try {
    logger.info({ serviceName, tenantId }, 'Creating Railway service');

    const railwayClient = new RailwayClient();
    const service = await railwayClient.createService(
      serviceName,
      'github:getly/multi-saas-backend'
    );

    logger.info({ serviceId: service.id }, 'Railway service created');

    // Set environment variables
    const envVars = {
      NODE_ENV: 'production',
      TENANT_ID: tenantId,
      COMPANY_ID: companyId,
      SUPABASE_URL: process.env.SUPABASE_URL || '',
      SUPABASE_SERVICE_KEY: process.env.SUPABASE_SERVICE_KEY || '',
      DATABASE_URL: process.env.DATABASE_URL || '',
      STRIPE_SECRET_KEY: process.env.STRIPE_SECRET_KEY || '',
      JWT_SECRET: process.env.JWT_SECRET || `secret-${tenantId}`,
      CORS_ORIGIN: process.env.CORS_ORIGIN || '*',
    };

    await railwayClient.setEnvironmentVariables(service.id, envVars);
    logger.info('Railway environment variables configured');

    // Configure health check
    await railwayClient.configureHealthCheck(service.id, '/health');
    logger.info('Railway health check configured');

    return service;
  } catch (error) {
    logger.error({ error }, 'Failed to create Railway service');
    throw error;
  }
}

export async function deployToRailway(params: RailwayDeploymentParams): Promise<any> {
  const { railwayServiceId, tenantId, companyId, logger } = params;

  try {
    logger.info({ railwayServiceId }, 'Deploying to Railway');

    const railwayClient = new RailwayClient();

    // Create deployment
    const deployment = await railwayClient.deployService(railwayServiceId);

    logger.info(
      { deploymentId: deployment.id, status: deployment.status },
      'Railway deployment created'
    );

    // Wait for deployment to complete (with timeout)
    let deploymentStatus = deployment;
    let attempts = 0;
    const maxAttempts = 60;

    while (deploymentStatus.status !== 'SUCCESS' && deploymentStatus.status !== 'FAILED') {
      if (attempts >= maxAttempts) {
        throw new Error(`Deployment timeout after ${maxAttempts} attempts`);
      }

      await new Promise((resolve) => setTimeout(resolve, 5000)); // Wait 5 seconds
      deploymentStatus = await railwayClient.getDeploymentStatus(deployment.id);
      attempts++;
      logger.debug({ status: deploymentStatus.status, attempts }, 'Waiting for deployment');
    }

    if (deploymentStatus.status !== 'SUCCESS') {
      throw new Error(`Deployment failed with status: ${deploymentStatus.status}`);
    }

    logger.info({ deploymentUrl: deploymentStatus.url }, 'Railway deployment ready');

    return {
      id: deployment.id,
      url: deploymentStatus.url || `https://${railwayServiceId}.railway.app`,
      status: deploymentStatus.status,
    };
  } catch (error) {
    logger.error({ error }, 'Failed to deploy to Railway');
    throw error;
  }
}
