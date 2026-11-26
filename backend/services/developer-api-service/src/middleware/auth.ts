import { Request, Response, NextFunction } from 'express';
import crypto from 'crypto';
import { logger } from '../lib/logger';
import { createError, ErrorCodes } from '../lib/errors';
import { supabaseAdmin } from '../lib/supabase';

declare global {
  namespace Express {
    interface Request {
      developerId?: string;
      apiKeyId?: string;
    }
  }
}

export async function apiKeyAuth(req: Request, res: Response, next: NextFunction) {
  try {
    const apiKey = req.headers['x-api-key'] as string ||
                   req.headers['authorization']?.replace('Bearer ', '');

    if (!apiKey) {
      throw createError(401, ErrorCodes.UNAUTHORIZED, 'API key is required');
    }

    // Hash the API key to compare with stored hash
    const keyHash = crypto
      .createHash('sha256')
      .update(apiKey)
      .digest('hex');

    // Get API key from database
    const { data: keyData, error } = await supabaseAdmin
      .from('api_keys')
      .select('id, developer_id, is_active, expires_at')
      .eq('key_hash', keyHash)
      .single();

    if (error || !keyData) {
      logger.warn(`Invalid API key attempted: ${apiKey.substring(0, 10)}...`);
      throw createError(401, ErrorCodes.INVALID_API_KEY, 'Invalid API key');
    }

    if (!keyData.is_active) {
      logger.warn(`Revoked API key used: ${keyData.id}`);
      throw createError(401, ErrorCodes.INVALID_API_KEY, 'API key is revoked');
    }

    if (keyData.expires_at && new Date(keyData.expires_at) < new Date()) {
      logger.warn(`Expired API key used: ${keyData.id}`);
      throw createError(401, ErrorCodes.EXPIRED_API_KEY, 'API key has expired');
    }

    // Update last used timestamp
    await supabaseAdmin
      .from('api_keys')
      .update({ last_used_at: new Date().toISOString() })
      .eq('id', keyData.id);

    // Attach to request
    req.developerId = keyData.developer_id;
    req.apiKeyId = keyData.id;

    logger.debug(`API key authenticated for developer: ${keyData.developer_id}`);
    next();
  } catch (err: any) {
    if (err.statusCode) {
      return res.status(err.statusCode).json({
        error: err.code,
        message: err.message,
        timestamp: new Date().toISOString(),
      });
    }

    logger.error('Auth middleware error:', err);
    res.status(500).json({
      error: 'INTERNAL_ERROR',
      message: 'Authentication failed',
      timestamp: new Date().toISOString(),
    });
  }
}

export async function emailVerificationAuth(req: Request, res: Response, next: NextFunction) {
  try {
    const email = req.headers['x-developer-email'] as string;
    const verificationCode = req.headers['x-verification-code'] as string;

    if (!email || !verificationCode) {
      throw createError(401, ErrorCodes.UNAUTHORIZED, 'Email and verification code required');
    }

    // Get developer by email
    const { data: developer, error: devError } = await supabaseAdmin
      .from('developer_accounts')
      .select('id')
      .eq('email', email)
      .single();

    if (devError || !developer) {
      throw createError(401, ErrorCodes.UNAUTHORIZED, 'Developer not found');
    }

    // Verify code (in production, check against stored verification codes table)
    const expectedCode = crypto
      .createHash('sha256')
      .update(email + process.env.VERIFICATION_SECRET)
      .digest('hex')
      .substring(0, 6);

    if (verificationCode !== expectedCode) {
      throw createError(401, ErrorCodes.UNAUTHORIZED, 'Invalid verification code');
    }

    req.developerId = developer.id;
    next();
  } catch (err: any) {
    if (err.statusCode) {
      return res.status(err.statusCode).json({
        error: err.code,
        message: err.message,
        timestamp: new Date().toISOString(),
      });
    }

    logger.error('Email verification error:', err);
    res.status(500).json({
      error: 'INTERNAL_ERROR',
      message: 'Verification failed',
      timestamp: new Date().toISOString(),
    });
  }
}

export function requireDeveloperId(req: Request, res: Response, next: NextFunction) {
  if (!req.developerId) {
    return res.status(401).json({
      error: ErrorCodes.UNAUTHORIZED,
      message: 'Developer ID not found in request',
      timestamp: new Date().toISOString(),
    });
  }

  next();
}
