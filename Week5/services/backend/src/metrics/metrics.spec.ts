import { INestApplication } from '@nestjs/common';
import { Test } from '@nestjs/testing';
import { AppModule } from '../app.module';
import { registry } from './metrics';

describe('Metrics and chaos endpoints', () => {
  let app: INestApplication;
  let baseUrl: string;

  beforeAll(async () => {
    process.env.CHAOS_ENABLED = 'true';
    const moduleRef = await Test.createTestingModule({ imports: [AppModule] }).compile();
    app = moduleRef.createNestApplication({ logger: false });
    await app.listen(0, '127.0.0.1');
    baseUrl = await app.getUrl();
  });

  afterAll(async () => {
    await app.close();
    delete process.env.CHAOS_ENABLED;
  });

  it('counts requests by route pattern and status code', async () => {
    await fetch(`${baseUrl}/health`);
    await fetch(`${baseUrl}/simulate/error`);
    const body = await (await fetch(`${baseUrl}/metrics`)).text();
    expect(body).toMatch(/http_requests_total\{[^}]*route="\/health"[^}]*status_code="200"/);
    expect(body).toMatch(/http_requests_total\{[^}]*route="\/simulate\/error"[^}]*status_code="500"/);
    expect(body).toContain('http_request_duration_seconds_bucket');
    expect(body).toContain('nodejs_eventloop_lag_seconds');
  });

  it('does not count /metrics itself and labels unknown paths as "unmatched"', async () => {
    await fetch(`${baseUrl}/does-not-exist-123`);
    const metrics = await registry.getSingleMetricAsString('http_requests_total');
    expect(metrics).not.toContain('route="/metrics"');
    expect(metrics).not.toContain('does-not-exist-123');
    expect(metrics).toMatch(/route="unmatched"[^}]*status_code="404"/);
  });

  it('/simulate/slow waits for the requested delay', async () => {
    const start = Date.now();
    const res = await fetch(`${baseUrl}/simulate/slow?ms=200`);
    expect(res.status).toBe(200);
    expect(Date.now() - start).toBeGreaterThanOrEqual(190);
  });

  it('chaos endpoints return 404 when CHAOS_ENABLED is not "true"', async () => {
    process.env.CHAOS_ENABLED = 'false';
    const res = await fetch(`${baseUrl}/simulate/error`);
    expect(res.status).toBe(404);
    process.env.CHAOS_ENABLED = 'true';
  });
});
