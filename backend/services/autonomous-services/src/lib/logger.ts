import pino from 'pino';

const pinoLogger = pino({
  level: process.env.LOG_LEVEL || 'info',
  transport: process.env.NODE_ENV === 'development'
    ? {
        target: 'pino-pretty',
        options: {
          colorize: true,
          singleLine: false,
          translateTime: 'SYS:standard',
          ignore: 'pid,hostname',
        },
      }
    : undefined,
});

export interface LogContext {
  tenantId?: string;
  userId?: string;
  requestId?: string;
  [key: string]: any;
}

export class Logger {
  private context: LogContext = {};

  constructor(context?: LogContext) {
    if (context) {
      this.context = context;
    }
  }

  private getLogger() {
    return pinoLogger.child(this.context);
  }

  info(message: string, data?: any) {
    this.getLogger().info({ msg: message, ...data });
  }

  error(message: string, error?: Error | string, data?: any) {
    this.getLogger().error({ msg: message, error, ...data });
  }

  warn(message: string, data?: any) {
    this.getLogger().warn({ msg: message, ...data });
  }

  debug(message: string, data?: any) {
    this.getLogger().debug({ msg: message, ...data });
  }

  withContext(additionalContext: LogContext): Logger {
    return new Logger({ ...this.context, ...additionalContext });
  }
}

export const logger = new Logger();
