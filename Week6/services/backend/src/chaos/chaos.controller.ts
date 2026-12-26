import {
  Controller,
  Get,
  InternalServerErrorException,
  NotFoundException,
  Query,
} from '@nestjs/common';

const MAX_DELAY_MS = 10_000;

/**
 * Endpoints that break things on purpose, used to test the alerts (see docs/RUNBOOK.md).
 * They only exist when CHAOS_ENABLED=true (set from Helm values: backend.chaos.enabled).
 */
@Controller('simulate')
export class ChaosController {
  private ensureEnabled(): void {
    if (process.env.CHAOS_ENABLED !== 'true') {
      throw new NotFoundException();
    }
  }

  /** Always answers 500: drives the HighErrorRate alert. */
  @Get('error')
  simulateError(): never {
    this.ensureEnabled();
    throw new InternalServerErrorException('Simulated failure (chaos test)');
  }

  /** Waits ?ms= milliseconds (default 1500, max 10000): drives the HighLatency alert. */
  @Get('slow')
  async simulateSlow(@Query('ms') ms?: string) {
    this.ensureEnabled();
    const parsed = Number(ms ?? 1500);
    const delay = Math.min(Math.max(Number.isFinite(parsed) ? parsed : 1500, 0), MAX_DELAY_MS);
    await new Promise((resolve) => setTimeout(resolve, delay));
    return { service: 'backend', simulated: 'slow', delayMs: delay };
  }

  /** Exits the process after answering: repeated calls drive the PodCrashLooping alert. */
  @Get('crash')
  simulateCrash() {
    this.ensureEnabled();
    setTimeout(() => process.exit(1), 100);
    return { service: 'backend', simulated: 'crash', message: 'Process exits in 100 ms' };
  }
}
