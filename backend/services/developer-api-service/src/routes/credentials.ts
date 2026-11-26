import { Router, Request, Response } from 'express';
import crypto from 'crypto';
import { v4 as uuidv4 } from 'uuid';
import Joi from 'joi';
import { logger } from '../lib/logger';
import { asyncHandler, createError, ErrorCodes } from '../lib/errors';
import { supabaseAdmin, getApiKeysByDeveloper } from '../lib/supabase';

const router = Router();

// Validation schemas
const generateKeySchema = Joi.object({
  name: Joi.string().required().min(1).max(255),
  expiresIn: Joi.number().optional().description('Expiration time in days'),
});

// Generate new API key
router.post(
  '/api-keys',
  asyncHandler(async (req: Request, res: Response) => {
    const { error, value } = generateKeySchema.validate(req.body);

    if (error) {
      throw createError(400, ErrorCodes.VALIDATION_ERROR, error.message);
    }

    const { name, expiresIn } = value;
    const developerId = req.developerId!;
    const keyId = uuidv4();
    const rawKey = `dev_${uuidv4().replace(/-/g, '')}`;
    const keyHash = crypto.createHash('sha256').update(rawKey).digest('hex');

    try {
      const expiresAt = expiresIn
        ? new Date(Date.now() + expiresIn * 24 * 60 * 60 * 1000).toISOString()
        : null;

      const { error: insertError } = await supabaseAdmin.from('api_keys').insert({
        id: keyId,
        developer_id: developerId,
        name,
        key_hash: keyHash,
        is_active: true,
        expires_at: expiresAt,
      });

      if (insertError) {
        logger.error(`Failed to generate API key: ${insertError.message}`);
        throw createError(500, ErrorCodes.INTERNAL_ERROR, 'Failed to generate API key');
      }

      logger.info(`API key generated for developer: ${developerId}`);

      res.status(201).json({
        id: keyId,
        name,
        key: rawKey,
        message: 'Save this key securely. You will not be able to see it again.',
        expiresAt,
        createdAt: new Date().toISOString(),
      });
    } catch (err: any) {
      if (err.statusCode) throw err;

      logger.error(`Error generating API key: ${err.message}`, err);
      throw createError(500, ErrorCodes.INTERNAL_ERROR, 'Failed to generate API key');
    }
  })
);

// List API keys
router.get(
  '/api-keys',
  asyncHandler(async (req: Request, res: Response) => {
    const developerId = req.developerId!;

    try {
      const keys = await getApiKeysByDeveloper(developerId);

      // Hide the actual key hash in response
      const sanitizedKeys = keys.map((key) => ({
        id: key.id,
        name: key.name,
        prefix: `dev_${key.key_hash.substring(0, 8)}`,
        lastUsedAt: key.last_used_at,
        expiresAt: key.expires_at,
        isActive: key.is_active,
        createdAt: key.created_at,
        revokedAt: key.revoked_at,
      }));

      res.json({
        total: sanitizedKeys.length,
        items: sanitizedKeys,
      });
    } catch (err) {
      logger.error(`Error listing API keys for developer ${developerId}:`, err);
      throw createError(500, ErrorCodes.INTERNAL_ERROR, 'Failed to list API keys');
    }
  })
);

// Revoke API key
router.delete(
  '/api-keys/:keyId',
  asyncHandler(async (req: Request, res: Response) => {
    const { keyId } = req.params;
    const developerId = req.developerId!;

    try {
      // Verify ownership
      const { data: keyData, error: selectError } = await supabaseAdmin
        .from('api_keys')
        .select('developer_id')
        .eq('id', keyId)
        .single();

      if (selectError || !keyData) {
        throw createError(404, ErrorCodes.NOT_FOUND, 'API key not found');
      }

      if (keyData.developer_id !== developerId) {
        throw createError(403, ErrorCodes.FORBIDDEN, 'You do not have permission to revoke this API key');
      }

      // Revoke the key
      const { error } = await supabaseAdmin
        .from('api_keys')
        .update({
          is_active: false,
          revoked_at: new Date().toISOString(),
        })
        .eq('id', keyId);

      if (error) {
        throw createError(500, ErrorCodes.INTERNAL_ERROR, 'Failed to revoke API key');
      }

      logger.info(`API key revoked: ${keyId} for developer: ${developerId}`);

      res.json({
        message: 'API key revoked successfully',
        id: keyId,
      });
    } catch (err: any) {
      if (err.statusCode) throw err;

      logger.error(`Error revoking API key ${keyId}:`, err);
      throw createError(500, ErrorCodes.INTERNAL_ERROR, 'Failed to revoke API key');
    }
  })
);

// Rotate API key (revoke old, generate new)
router.post(
  '/api-keys/:keyId/rotate',
  asyncHandler(async (req: Request, res: Response) => {
    const { keyId } = req.params;
    const developerId = req.developerId!;

    try {
      // Get old key
      const { data: oldKey, error: selectError } = await supabaseAdmin
        .from('api_keys')
        .select('id, name, developer_id')
        .eq('id', keyId)
        .single();

      if (selectError || !oldKey) {
        throw createError(404, ErrorCodes.NOT_FOUND, 'API key not found');
      }

      if (oldKey.developer_id !== developerId) {
        throw createError(403, ErrorCodes.FORBIDDEN, 'You do not have permission to rotate this API key');
      }

      // Generate new key
      const newKeyId = uuidv4();
      const rawKey = `dev_${uuidv4().replace(/-/g, '')}`;
      const keyHash = crypto.createHash('sha256').update(rawKey).digest('hex');

      // Create new key and revoke old one in transaction
      const { error: insertError } = await supabaseAdmin.from('api_keys').insert({
        id: newKeyId,
        developer_id: developerId,
        name: `${oldKey.name} (rotated)`,
        key_hash: keyHash,
        is_active: true,
      });

      if (insertError) {
        throw createError(500, ErrorCodes.INTERNAL_ERROR, 'Failed to rotate API key');
      }

      await supabaseAdmin
        .from('api_keys')
        .update({
          is_active: false,
          revoked_at: new Date().toISOString(),
        })
        .eq('id', keyId);

      logger.info(`API key rotated: ${keyId} → ${newKeyId} for developer: ${developerId}`);

      res.status(201).json({
        id: newKeyId,
        name: `${oldKey.name} (rotated)`,
        key: rawKey,
        message: 'Old key has been revoked. Save this key securely.',
        createdAt: new Date().toISOString(),
      });
    } catch (err: any) {
      if (err.statusCode) throw err;

      logger.error(`Error rotating API key ${keyId}:`, err);
      throw createError(500, ErrorCodes.INTERNAL_ERROR, 'Failed to rotate API key');
    }
  })
);

export default router;
