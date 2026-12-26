import { INestApplication } from '@nestjs/common';
import { Test } from '@nestjs/testing';
import { AppModule } from '../app.module';

describe('Simulated bad release (canary rollback test)', () => {
  let app: INestApplication;
  let baseUrl: string;

  beforeAll(async () => {
    const moduleRef = await Test.createTestingModule({ imports: [AppModule] }).compile();
    app = moduleRef.createNestApplication({ logger: false });
    await app.listen(0, '127.0.0.1');
    baseUrl = await app.getUrl();
  });

  beforeEach(() => {
    process.env.CHAOS_ENABLED = 'true';
  });

  afterEach(() => {
    delete process.env.CHAOS_ENABLED;
    delete process.env.FAULT_ERROR_PERCENT;
    delete process.env.FAULT_LATENCY_MS;
  });

  afterAll(async () => {
    await app.close();
  });

  it('is healthy by default', async () => {
    expect((await fetch(`${baseUrl}/info`)).status).toBe(200);
  });

  it('fails requests, counts them per route, and keeps /health and /metrics working', async () => {
    process.env.FAULT_ERROR_PERCENT = '100';
    expect((await fetch(`${baseUrl}/info`)).status).toBe(500);
    expect((await fetch(`${baseUrl}/health`)).status).toBe(200);
    const metrics = await fetch(`${baseUrl}/metrics`);
    expect(metrics.status).toBe(200);
    expect(await metrics.text()).toMatch(
      /http_requests_total\{[^}]*route="\/info"[^}]*status_code="500"/,
    );
  });

  it('delays requests', async () => {
    process.env.FAULT_LATENCY_MS = '200';
    const start = Date.now();
    expect((await fetch(`${baseUrl}/info`)).status).toBe(200);
    expect(Date.now() - start).toBeGreaterThanOrEqual(190);
  });

  it('does nothing when CHAOS_ENABLED is not "true" or the value is not a number', async () => {
    process.env.FAULT_ERROR_PERCENT = 'abc';
    expect((await fetch(`${baseUrl}/info`)).status).toBe(200);
    process.env.FAULT_ERROR_PERCENT = '100';
    process.env.CHAOS_ENABLED = 'false';
    expect((await fetch(`${baseUrl}/info`)).status).toBe(200);
  });
});
