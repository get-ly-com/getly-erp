import axios, { AxiosInstance } from 'axios';

/**
 * Example client for Getly Provisioning Service
 * Shows how to provision new SaaS instances
 */

interface ProvisioningRequest {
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

class ProvisioningClient {
  private client: AxiosInstance;

  constructor(baseURL: string, apiKey: string) {
    this.client = axios.create({
      baseURL,
      headers: {
        'Authorization': `Bearer ${apiKey}`,
        'Content-Type': 'application/json',
      },
    });
  }

  /**
   * Provision a new SaaS instance
   */
  async provision(request: ProvisioningRequest) {
    try {
      const response = await this.client.post('/provision', request);
      return response.data;
    } catch (error) {
      throw this.handleError(error);
    }
  }

  /**
   * Get provisioning status
   */
  async getStatus(tenantId: string) {
    try {
      const response = await this.client.get(`/provision/status/${tenantId}`);
      return response.data;
    } catch (error) {
      throw this.handleError(error);
    }
  }

  /**
   * List all provisioned tenants
   */
  async listTenants(limit = 50, offset = 0) {
    try {
      const response = await this.client.get('/provision/list', {
        params: { limit, offset },
      });
      return response.data;
    } catch (error) {
      throw this.handleError(error);
    }
  }

  /**
   * Deprovision a tenant
   */
  async deprovision(tenantId: string) {
    try {
      const response = await this.client.post(`/provision/deprovision/${tenantId}`);
      return response.data;
    } catch (error) {
      throw this.handleError(error);
    }
  }

  /**
   * Check service health
   */
  async health() {
    try {
      const response = await this.client.get('/health');
      return response.data;
    } catch (error) {
      throw this.handleError(error);
    }
  }

  private handleError(error: any) {
    if (error.response) {
      return new Error(
        `API Error: ${error.response.status} - ${JSON.stringify(error.response.data)}`
      );
    }
    return new Error(`Request failed: ${error.message}`);
  }
}

// Example usage
async function main() {
  const client = new ProvisioningClient(
    'http://localhost:3001/api',
    process.env.PROVISIONING_API_KEY || 'dev-api-key'
  );

  try {
    // Check service health
    console.log('Checking service health...');
    const health = await client.health();
    console.log('Health:', health);

    // Provision a new tenant
    console.log('\nProvisioning new tenant...');
    const provisionResult = await client.provision({
      companyId: 'comp_' + Date.now(),
      companyName: 'Acme Corporation',
      email: 'admin@acme.com',
      subdomain: 'acme',
      customDomain: 'acme.com',
      plan: 'professional',
      country: 'US',
      industry: 'Manufacturing',
      userId: 'user_123',
    });
    console.log('Provision Result:', provisionResult);

    if (provisionResult.success) {
      const tenantId = provisionResult.data.tenantId;

      // Poll for status
      console.log('\nPolling provisioning status...');
      for (let i = 0; i < 5; i++) {
        await new Promise((resolve) => setTimeout(resolve, 3000)); // Wait 3s

        const status = await client.getStatus(tenantId);
        console.log(`Status [${i + 1}]:`, status.data.status);

        if (status.data.status === 'active') {
          break;
        }
      }

      // List tenants
      console.log('\nListing tenants...');
      const tenants = await client.listTenants(10, 0);
      console.log(`Found ${tenants.data.length} tenants`);
    }
  } catch (error) {
    console.error('Error:', error instanceof Error ? error.message : error);
  }
}

// Run if executed directly
if (require.main === module) {
  main();
}

export { ProvisioningClient, ProvisioningRequest };
