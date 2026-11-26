import express, { Application, Request, Response, NextFunction } from 'express';
import cors from 'cors';
import { v4 as uuidv4 } from 'uuid';
import { logger } from './lib/logger';
import { authMiddleware, rateLimitMiddleware, errorHandler } from './middleware/auth';
import provisionRoutes from './routes/provision';
import webhookRoutes from './routes/webhooks';

export interface AuthRequest extends Request {
  requestId?: string;
  apiKey?: string;
}

const app: Application = express();
const PORT = process.env.PORT || 3001;
const NODE_ENV = process.env.NODE_ENV || 'development';

// Middleware for request logging
app.use((req: AuthRequest, res: Response, next: NextFunction) => {
  req.requestId = req.get('x-request-id') || uuidv4();
  res.setHeader('x-request-id', req.requestId);
  logger.info(
    {
      method: req.method,
      path: req.path,
      requestId: req.requestId,
    },
    'Incoming request'
  );
  next();
});

// CORS configuration
app.use(
  cors({
    origin: process.env.CORS_ORIGIN?.split(',') || '*',
    credentials: true,
    methods: ['GET', 'POST', 'PUT', 'DELETE', 'PATCH', 'OPTIONS'],
    allowedHeaders: ['Content-Type', 'Authorization', 'X-Request-ID'],
  })
);

// Body parsing middleware
app.use(express.json({ limit: '10mb' }));
app.use(express.urlencoded({ limit: '10mb', extended: true }));

// Health check endpoint (no auth required)
app.get('/health', (req: AuthRequest, res: Response) => {
  res.json({
    status: 'healthy',
    service: 'provisioning-service',
    timestamp: new Date().toISOString(),
    uptime: process.uptime(),
    requestId: req.requestId,
  });
});

// Ready check endpoint (no auth required)
app.get('/ready', (req: AuthRequest, res: Response) => {
  const ready = process.env.SUPABASE_URL && process.env.VERCEL_API_TOKEN && process.env.RAILWAY_API_TOKEN;

  if (!ready) {
    res.status(503).json({
      status: 'not_ready',
      service: 'provisioning-service',
      missing: [
        !process.env.SUPABASE_URL && 'SUPABASE_URL',
        !process.env.VERCEL_API_TOKEN && 'VERCEL_API_TOKEN',
        !process.env.RAILWAY_API_TOKEN && 'RAILWAY_API_TOKEN',
      ].filter(Boolean),
      requestId: req.requestId,
    });
    return;
  }

  res.json({
    status: 'ready',
    service: 'provisioning-service',
    timestamp: new Date().toISOString(),
    requestId: req.requestId,
  });
});

// API documentation endpoint
app.get('/api', (req: AuthRequest, res: Response) => {
  res.json({
    service: 'Getly Provisioning Service',
    version: '1.0.0',
    description: 'Microservice for provisioning SaaS instances',
    endpoints: {
      health: {
        method: 'GET',
        path: '/health',
        description: 'Service health check',
        auth: false,
      },
      ready: {
        method: 'GET',
        path: '/ready',
        description: 'Service readiness check',
        auth: false,
      },
      provision: {
        method: 'POST',
        path: '/api/provision',
        description: 'Provision new SaaS instance',
        auth: true,
        body: {
          companyId: 'string',
          companyName: 'string',
          email: 'string',
          subdomain: 'string',
          customDomain: 'string (optional)',
          plan: 'starter|professional|enterprise',
          country: 'string',
          industry: 'string',
          userId: 'string',
        },
      },
      status: {
        method: 'GET',
        path: '/api/provision/status/:tenantId',
        description: 'Get provisioning status',
        auth: true,
      },
      list: {
        method: 'GET',
        path: '/api/provision/list',
        description: 'List all provisioned tenants',
        auth: true,
        query: {
          limit: 'number (default: 50, max: 100)',
          offset: 'number (default: 0)',
        },
      },
      deprovision: {
        method: 'POST',
        path: '/api/provision/deprovision/:tenantId',
        description: 'Deprovision a tenant',
        auth: true,
      },
      webhooks: {
        stripe: {
          method: 'POST',
          path: '/api/webhooks/stripe/:companyId',
          description: 'Stripe webhook receiver',
          auth: false,
        },
        vercel: {
          method: 'POST',
          path: '/api/webhooks/vercel/:tenantId',
          description: 'Vercel webhook receiver',
          auth: false,
        },
        railway: {
          method: 'POST',
          path: '/api/webhooks/railway/:tenantId',
          description: 'Railway webhook receiver',
          auth: false,
        },
      },
    },
    authentication: {
      type: 'Bearer Token',
      header: 'Authorization: Bearer <PROVISIONING_API_KEY>',
      environment: 'PROVISIONING_API_KEY',
    },
    requestId: req.requestId,
  });
});

// Apply authentication and rate limiting to API routes
app.use('/api/', authMiddleware);
app.use('/api/', rateLimitMiddleware);

// API routes
app.use('/api/provision', provisionRoutes);

// Webhook routes (no auth required)
app.use('/api/webhooks', webhookRoutes);

// 404 handler
app.use((req: AuthRequest, res: Response) => {
  res.status(404).json({
    error: 'Not Found',
    message: `Endpoint ${req.method} ${req.path} not found`,
    requestId: req.requestId,
  });
});

// Error handler (must be last)
app.use(errorHandler as any);

// Start server
const server = app.listen(PORT, () => {
  logger.info({ port: PORT, env: NODE_ENV }, 'Provisioning service started');
  console.log(`\n${'='.repeat(60)}`);
  console.log(`Provisioning Service Running`);
  console.log(`${'='.repeat(60)}`);
  console.log(`Port: ${PORT}`);
  console.log(`Environment: ${NODE_ENV}`);
  console.log(`\nEndpoints:`);
  console.log(`  Health: http://localhost:${PORT}/health`);
  console.log(`  Ready: http://localhost:${PORT}/ready`);
  console.log(`  API Docs: http://localhost:${PORT}/api`);
  console.log(`\nAuthentication:`);
  console.log(`  Header: Authorization: Bearer <PROVISIONING_API_KEY>`);
  console.log(`${'='.repeat(60)}\n`);
});

// Graceful shutdown
process.on('SIGTERM', () => {
  logger.info('SIGTERM signal received: closing HTTP server');
  server.close(() => {
    logger.info('HTTP server closed');
    process.exit(0);
  });
});

process.on('SIGINT', () => {
  logger.info('SIGINT signal received: closing HTTP server');
  server.close(() => {
    logger.info('HTTP server closed');
    process.exit(0);
  });
});

// Unhandled rejection handler
process.on('unhandledRejection', (reason, promise) => {
  logger.error({ reason, promise }, 'Unhandled rejection');
});

// Uncaught exception handler
process.on('uncaughtException', (error) => {
  logger.error({ error }, 'Uncaught exception');
  process.exit(1);
});

export default app;
