import { Injectable, NestMiddleware } from '@nestjs/common';
import type { NextFunction, Request, Response } from 'express';
import { httpRequestDuration, httpRequestsTotal } from './metrics';

/**
 * Records request count and latency for every request.
 * The "route" label uses the matched route pattern (e.g. /simulate/slow), never the raw URL,
 * so query strings or random paths can't create thousands of time series.
 */
@Injectable()
export class MetricsMiddleware implements NestMiddleware {
  use(req: Request, res: Response, next: NextFunction): void {
    const path = req.originalUrl.split('?')[0];
    if (path === '/metrics') {
      next();
      return;
    }
    const stopTimer = httpRequestDuration.startTimer();
    res.on('finish', () => {
      const route: string = (req.route as { path?: string } | undefined)?.path ?? 'unmatched';
      const labels = {
        method: req.method,
        route,
        status_code: String(res.statusCode),
      };
      stopTimer(labels);
      httpRequestsTotal.inc(labels);
    });
    next();
  }
}
