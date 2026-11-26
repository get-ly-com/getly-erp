import dotenv from 'dotenv';
import express from 'express';
import cors from 'cors';
import { initializeDatabase } from './lib/database';
import { logger } from './lib/logger';
import { scheduler } from './scheduler';
import { validateApiKey, requireAuth } from './middleware/auth';
import autonomousRoutes from './routes/autonomous';
import complianceRoutes from './routes/compliance';

// Load environment variables
dotenv.config();

const app = express();
const PORT = process.env.PORT || 3004;

// Middleware
app.use(cors());
app.use(express.json());
app.use(express.urlencoded({ extended: true }));

// Health check
app.get('/health', (req, res) => {
  res.json({
    status: 'ok',
    timestamp: new Date().toISOString(),
    service: 'autonomous-services',
  });
});

// Status endpoint
app.get('/status', (req, res) => {
  res.json({
    service: 'autonomous-services',
    version: '1.0.0',
    status: 'running',
    timestamp: new Date().toISOString(),
    port: PORT,
  });
});

// Manual task trigger (for testing/debugging)
app.post('/tasks/:taskName/run', async (req, res) => {
  try {
    const { taskName } = req.params;
    logger.info('Manual task trigger', { taskName });

    const result = await scheduler.manualRun(taskName);
    if (result) {
      res.json({ message: `Task ${taskName} executed successfully` });
    } else {
      res.status(400).json({ error: `Unknown task: ${taskName}` });
    }
  } catch (error) {
    logger.error('Manual task execution failed', error);
    res.status(500).json({ error: 'Task execution failed' });
  }
});

// API routes - require authentication
app.use('/api/v1/autonomous', validateApiKey, autonomousRoutes);
app.use('/api/v1/compliance', validateApiKey, complianceRoutes);

// Get model statistics
app.get('/api/v1/models/stats', validateApiKey, async (req, res) => {
  try {
    const { aiTraining } = await import('./lib/ai-training');
    const stats = await aiTraining.getModelStats();
    res.json({ models: stats });
  } catch (error) {
    logger.error('Failed to fetch model stats', error);
    res.status(500).json({ error: 'Failed to fetch model statistics' });
  }
});

// Health metrics
app.get('/metrics', (req, res) => {
  res.json({
    service: 'autonomous-services',
    uptime: process.uptime(),
    memory: process.memoryUsage(),
    timestamp: new Date().toISOString(),
  });
});

// Error handling middleware
app.use((err: any, req: express.Request, res: express.Response, next: express.NextFunction) => {
  logger.error('Unhandled error', err);
  res.status(err.status || 500).json({
    error: 'Internal server error',
    message: process.env.NODE_ENV === 'development' ? err.message : 'An error occurred',
  });
});

// 404 handler
app.use((req, res) => {
  res.status(404).json({
    error: 'Not found',
    path: req.path,
  });
});

// Start server
async function start() {
  try {
    logger.info('Starting autonomous services');

    // Initialize database
    initializeDatabase();
    logger.info('Database connected');

    // Initialize scheduler
    scheduler.initialize();
    logger.info('Scheduler initialized');

    // Start server
    app.listen(PORT, () => {
      logger.info(`Autonomous services listening on port ${PORT}`);
      logger.info(`Health check: http://localhost:${PORT}/health`);
      logger.info(`API endpoint: http://localhost:${PORT}/api/v1/autonomous`);
    });

    // Graceful shutdown
    process.on('SIGTERM', () => {
      logger.info('SIGTERM received, shutting down gracefully');
      scheduler.stop();
      process.exit(0);
    });

    process.on('SIGINT', () => {
      logger.info('SIGINT received, shutting down gracefully');
      scheduler.stop();
      process.exit(0);
    });
  } catch (error) {
    logger.error('Failed to start service', error);
    process.exit(1);
  }
}

start();

export default app;
