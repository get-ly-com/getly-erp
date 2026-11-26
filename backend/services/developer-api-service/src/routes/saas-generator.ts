import { Router, Request, Response } from 'express';
import { v4 as uuidv4 } from 'uuid';
import Joi from 'joi';
import { logger } from '../lib/logger';
import { asyncHandler, createError, ErrorCodes } from '../lib/errors';
import { supabaseAdmin, getDeveloperSaasInstances, getSaasInstance } from '../lib/supabase';
import axios from 'axios';

const router = Router();

// Validation schemas
const createSaasSchema = Joi.object({
  name: Joi.string().required().min(1).max(255),
  plan: Joi.string().required().valid('starter', 'professional', 'enterprise'),
  environment: Joi.string().required().valid('development', 'staging', 'production'),
  subdomain: Joi.string().optional().min(3).max(63),
  metadata: Joi.object().optional(),
});

const updateStatusSchema = Joi.object({
  status: Joi.string().required().valid('pending', 'provisioning', 'active', 'failed', 'suspended', 'deleted'),
  errorMessage: Joi.string().optional(),
  url: Joi.string().optional().uri(),
});

// Create new SaaS instance
router.post(
  '/create',
  asyncHandler(async (req: Request, res: Response) => {
    const { error, value } = createSaasSchema.validate(req.body);

    if (error) {
      throw createError(400, ErrorCodes.VALIDATION_ERROR, error.message);
    }

    const { name, plan, environment, subdomain, metadata } = value;
    const developerId = req.developerId!;
    const saasId = uuidv4();
    const finalSubdomain = subdomain || `${saasId.substring(0, 8)}`;

    try {
      // Create SaaS instance record
      const { data: saasInstance, error: insertError } = await supabaseAdmin
        .from('saas_instances')
        .insert({
          id: saasId,
          developer_id: developerId,
          name,
          subdomain: finalSubdomain,
          plan,
          environment,
          status: 'pending',
          metadata: metadata || {},
        })
        .select()
        .single();

      if (insertError) {
        logger.error(`Failed to create SaaS instance: ${insertError.message}`);
        throw createError(400, ErrorCodes.CONFLICT, 'Failed to create SaaS instance', insertError);
      }

      logger.info(`SaaS instance created: ${saasId} for developer: ${developerId}`);

      // Trigger provisioning service asynchronously
      triggerProvisioning(saasId, developerId, finalSubdomain, plan, environment).catch((err) => {
        logger.error(`Failed to trigger provisioning for ${saasId}:`, err);
      });

      res.status(202).json({
        id: saasId,
        status: 'pending',
        subdomain: finalSubdomain,
        name,
        plan,
        environment,
        message: 'SaaS instance creation initiated. Check status endpoint for updates.',
        createdAt: saasInstance.created_at,
      });
    } catch (err: any) {
      logger.error(`Error creating SaaS instance: ${err.message}`, err);
      throw err;
    }
  })
);

// List developer's SaaS instances
router.post(
  '/list',
  asyncHandler(async (req: Request, res: Response) => {
    const developerId = req.developerId!;
    const { limit = 50, offset = 0 } = req.body;

    try {
      const instances = await getDeveloperSaasInstances(developerId);

      const paginated = instances.slice(offset, offset + limit);

      res.json({
        total: instances.length,
        limit,
        offset,
        items: paginated,
      });
    } catch (err) {
      logger.error(`Error listing SaaS instances for developer ${developerId}:`, err);
      throw createError(500, ErrorCodes.INTERNAL_ERROR, 'Failed to list SaaS instances');
    }
  })
);

// Get SaaS instance status
router.get(
  '/status/:saasId',
  asyncHandler(async (req: Request, res: Response) => {
    const { saasId } = req.params;
    const developerId = req.developerId!;

    try {
      const instance = await getSaasInstance(saasId);

      // Verify ownership
      if (instance.developer_id !== developerId) {
        throw createError(403, ErrorCodes.FORBIDDEN, 'You do not have permission to access this SaaS instance');
      }

      res.json({
        id: instance.id,
        name: instance.name,
        status: instance.status,
        url: instance.url,
        subdomain: instance.subdomain,
        plan: instance.plan,
        environment: instance.environment,
        errorMessage: instance.error_message,
        createdAt: instance.created_at,
        updatedAt: instance.updated_at,
      });
    } catch (err: any) {
      if (err.statusCode) throw err;

      logger.error(`Error fetching SaaS status for ${saasId}:`, err);
      throw createError(404, ErrorCodes.NOT_FOUND, 'SaaS instance not found');
    }
  })
);

// Delete SaaS instance
router.delete(
  '/:saasId',
  asyncHandler(async (req: Request, res: Response) => {
    const { saasId } = req.params;
    const developerId = req.developerId!;

    try {
      const instance = await getSaasInstance(saasId);

      // Verify ownership
      if (instance.developer_id !== developerId) {
        throw createError(403, ErrorCodes.FORBIDDEN, 'You do not have permission to delete this SaaS instance');
      }

      // Soft delete
      const { error } = await supabaseAdmin
        .from('saas_instances')
        .update({
          status: 'deleted',
          deleted_at: new Date().toISOString(),
        })
        .eq('id', saasId);

      if (error) {
        throw createError(500, ErrorCodes.INTERNAL_ERROR, 'Failed to delete SaaS instance');
      }

      logger.info(`SaaS instance deleted: ${saasId}`);

      // Trigger cleanup service
      triggerCleanup(saasId).catch((err) => {
        logger.error(`Failed to trigger cleanup for ${saasId}:`, err);
      });

      res.json({
        message: 'SaaS instance deleted successfully',
        id: saasId,
        status: 'deleted',
      });
    } catch (err: any) {
      if (err.statusCode) throw err;

      logger.error(`Error deleting SaaS instance ${saasId}:`, err);
      throw createError(404, ErrorCodes.NOT_FOUND, 'SaaS instance not found');
    }
  })
);

// Internal endpoint for provisioning service to update status
router.patch(
  '/:saasId/status',
  asyncHandler(async (req: Request, res: Response) => {
    const { saasId } = req.params;
    const { error: validationError, value } = updateStatusSchema.validate(req.body);

    if (validationError) {
      throw createError(400, ErrorCodes.VALIDATION_ERROR, validationError.message);
    }

    const { status, errorMessage, url } = value;

    try {
      const updateData: any = {
        status,
        updated_at: new Date().toISOString(),
      };

      if (errorMessage) {
        updateData.error_message = errorMessage;
      }

      if (url) {
        updateData.url = url;
      }

      const { data: instance, error } = await supabaseAdmin
        .from('saas_instances')
        .update(updateData)
        .eq('id', saasId)
        .select()
        .single();

      if (error) {
        throw createError(500, ErrorCodes.INTERNAL_ERROR, 'Failed to update status');
      }

      logger.info(`SaaS instance ${saasId} status updated to: ${status}`);

      // Emit webhook to developer
      await emitWebhook(saasId, 'saas.status_changed', {
        status,
        url,
        errorMessage,
      });

      res.json(instance);
    } catch (err: any) {
      if (err.statusCode) throw err;

      logger.error(`Error updating SaaS status for ${saasId}:`, err);
      throw createError(404, ErrorCodes.NOT_FOUND, 'SaaS instance not found');
    }
  })
);

// Helper functions
async function triggerProvisioning(
  saasId: string,
  developerId: string,
  subdomain: string,
  plan: string,
  environment: string
) {
  try {
    const provisioningServiceUrl = process.env.PROVISIONING_SERVICE_URL || 'http://provisioning-service:3001';

    await axios.post(`${provisioningServiceUrl}/api/v1/provision`, {
      saasId,
      developerId,
      subdomain,
      plan,
      environment,
      callbackUrl: `${process.env.DEVELOPER_API_URL || 'http://developer-api-service:3002'}/api/v1/saas-generator/${saasId}/status`,
    });

    logger.info(`Provisioning triggered for SaaS instance: ${saasId}`);
  } catch (err) {
    logger.error(`Failed to trigger provisioning for ${saasId}:`, err);
    throw err;
  }
}

async function triggerCleanup(saasId: string) {
  try {
    const provisioningServiceUrl = process.env.PROVISIONING_SERVICE_URL || 'http://provisioning-service:3001';

    await axios.post(`${provisioningServiceUrl}/api/v1/cleanup`, {
      saasId,
    });

    logger.info(`Cleanup triggered for SaaS instance: ${saasId}`);
  } catch (err) {
    logger.error(`Failed to trigger cleanup for ${saasId}:`, err);
    throw err;
  }
}

async function emitWebhook(saasId: string, eventType: string, data: any) {
  try {
    const { data: instance } = await supabaseAdmin
      .from('saas_instances')
      .select('developer_id')
      .eq('id', saasId)
      .single();

    if (instance) {
      // Store webhook event for later delivery
      await supabaseAdmin.from('webhook_events').insert({
        developer_id: instance.developer_id,
        event_type: eventType,
        data,
        saas_id: saasId,
      });
    }
  } catch (err) {
    logger.error(`Failed to emit webhook for ${saasId}:`, err);
  }
}

export default router;
