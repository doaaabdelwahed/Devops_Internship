import {
  CallHandler,
  ExecutionContext,
  Injectable,
  InternalServerErrorException,
  NestInterceptor,
} from '@nestjs/common';
import type { Request } from 'express';
import { Observable, switchMap, timer } from 'rxjs';

/** Must keep working, otherwise the pod is never Ready and no canary traffic reaches it. */
const EXCLUDED = new Set(['/health', '/metrics']);

function envNumber(name: string, max: number): number {
  const value = Number(process.env[name] ?? 0);
  return Number.isFinite(value) ? Math.min(Math.max(value, 0), max) : 0;
}

/**
 * Turns this version into a "bad release", to test the automated canary rollback.
 * FAULT_ERROR_PERCENT: share of requests answered with 500. FAULT_LATENCY_MS: extra delay.
 * Both come from Helm (backend.fault) and are ignored unless CHAOS_ENABLED=true.
 */
@Injectable()
export class FaultInterceptor implements NestInterceptor {
  intercept(context: ExecutionContext, next: CallHandler): Observable<unknown> {
    const path = context.switchToHttp().getRequest<Request>().path;
    if (process.env.CHAOS_ENABLED !== 'true' || EXCLUDED.has(path)) {
      return next.handle();
    }
    if (Math.random() * 100 < envNumber('FAULT_ERROR_PERCENT', 100)) {
      throw new InternalServerErrorException('Simulated bad release');
    }
    const latencyMs = envNumber('FAULT_LATENCY_MS', 10_000);
    return latencyMs > 0 ? timer(latencyMs).pipe(switchMap(() => next.handle())) : next.handle();
  }
}
