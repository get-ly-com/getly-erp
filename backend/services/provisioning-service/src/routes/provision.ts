import { Router, Response, Request } from 'express';
import ProvisioningService, { ProvisioningRequest } from '../provisioning';
import { createChildLogger } from '../lib/logger';

export interface AuthRequest extends Request {
  requestId?: string;
  apiKey?: string;
}

const router = Router();

interface ProvisionBody extends ProvisioningRequest {}

/**
 * POST /provision
 * Provision a new SaaS instance for a company
 */
router.post('/', async (req: AuthRequest, res: Response) => {
  const childLogger = createChildLogger({
    requestId: req.requestId,
    operation: 'POST /provision',
  });

  try {
    const body: ProvisionBody = req.body;

    // Validate required fields
    const requiredFields = ['companyId', 'companyName', 'email', 'subdomain', 'plan', 'country', 'industry', 'userId'];
    const missingFields = requiredFields.filter((field) => !body[field as keyof ProvisionBody]);

    if (missingFields.length > 0) {
      res.status(400).json({
        error: 'Bad Request',
        message: `Missing required fields: ${missingFields.join(', ')}`,
        requestId: req.requestId,
      });
      return;
    }

    // Validate plan
    const validPlans = ['starter', 'professional', 'enterprise'];
    if (!validPlans.includes(body.plan)) {
      res.status(400).json({
        error: 'Bad Request',
        message: `Invalid plan. Must be one of: ${validPlans.join(', ')}`,
        requestId: req.requestId,
      });
      return;
    }

    // Validate subdomain format
    const subdomainRegex = /^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$/i;
    if (!subdomainRegex.test(body.subdomain)) {
      res.status(400).json({
        error: 'Bad Request',
        message: 'Invalid subdomain format. Must be alphanumeric and hyphens only.',
        requestId: req.requestId,
      });
      return;
    }

    childLogger.info({ body }, 'Provisioning request received');

    const service = new ProvisioningService();
    const result = await service.provision(body);

    if (!result.success) {
      res.status(500).json({
        error: 'Provisioning Failed',
        result,
        requestId: req.requestId,
      });
      return;
    }

    res.status(201).json({
      success: true,
      data: result,
      requestId: req.requestId,
    });
  } catch (error) {
    const errorMessage = error instanceof Error ? error.message : 'Unknown error';
    childLogger.error({ error: errorMessage }, 'Provisioning request failed');

    res.status(500).json({
      error: 'Internal Server Error',
      message: errorMessage,
      requestId: req.requestId,
    });
  }
});

/**
 * GET /provision/status/:tenantId
 * Get provisioning status for a tenant
 */
router.get('/status/:tenantId', async (req: AuthRequest, res: Response) => {
  const { tenantId } = req.params;
  const childLogger = createChildLogger({
    tenantId,
    requestId: req.requestId,
    operation: 'GET /provision/status/:tenantId',
  });

  try {
    const service = new ProvisioningService();
    const status = await service.getProvisioningStatus(tenantId);

    if (!status) {
      res.status(404).json({
        error: 'Not Found',
        message: `Tenant ${tenantId} not found`,
        requestId: req.requestId,
      });
      return;
    }

    res.json({
      success: true,
      data: status,
      requestId: req.requestId,
    });
  } catch (error) {
    const errorMessage = error instanceof Error ? error.message : 'Unknown error';
    childLogger.error({ error: errorMessage }, 'Failed to get provisioning status');

    res.status(500).json({
      error: 'Internal Server Error',
      message: errorMessage,
      requestId: req.requestId,
    });
  }
});

/**
 * GET /provision/list
 * List all provisioned tenants (paginated)
 */
router.get('/list', async (req: AuthRequest, res: Response) => {
  const childLogger = createChildLogger({
    requestId: req.requestId,
    operation: 'GET /provision/list',
  });

  try {
    const limit = Math.min(parseInt(req.query.limit as string) || 50, 100);
    const offset = parseInt(req.query.offset as string) || 0;

    const service = new ProvisioningService();
    const tenants = await service.listProvisionedTenants(limit, offset);

    res.json({
      success: true,
      data: tenants,
      pagination: {
        limit,
        offset,
        count: tenants.length,
      },
      requestId: req.requestId,
    });
  } catch (error) {
    const errorMessage = error instanceof Error ? error.message : 'Unknown error';
    childLogger.error({ error: errorMessage }, 'Failed to list tenants');

    res.status(500).json({
      error: 'Internal Server Error',
      message: errorMessage,
      requestId: req.requestId,
    });
  }
});

/**
 * POST /provision/deprovision/:tenantId
 * Deprovision a tenant (cleanup)
 */
router.post('/deprovision/:tenantId', async (req: AuthRequest, res: Response) => {
  const { tenantId } = req.params;
  const childLogger = createChildLogger({
    tenantId,
    requestId: req.requestId,
    operation: 'POST /provision/deprovision/:tenantId',
  });

  try {
    childLogger.info('Starting deprovision process');

    // TODO: Implement deprovision logic
    // - Delete Vercel project
    // - Delete Railway service
    // - Delete Stripe account
    // - Delete domain records
    // - Mark tenant as deleted in database

    res.json({
      success: true,
      message: `Tenant ${tenantId} deprovision started`,
      requestId: req.requestId,
    });
  } catch (error) {
    const errorMessage = error instanceof Error ? error.message : 'Unknown error';
    childLogger.error({ error: errorMessage }, 'Failed to deprovision');

    res.status(500).json({
      error: 'Internal Server Error',
      message: errorMessage,
      requestId: req.requestId,
    });
  }
});

export default router;
