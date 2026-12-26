import {
  collectDefaultMetrics,
  Counter,
  Histogram,
  Registry,
} from 'prom-client';

// One registry for the whole app. Istio's sidecar scrapes /metrics and merges it
// with its own Envoy metrics on port 15020, so Prometheus never needs to cross mTLS.
export const registry = new Registry();
registry.setDefaultLabels({ service: 'backend' });
collectDefaultMetrics({ register: registry }); // CPU, memory, event loop lag, GC...

export const httpRequestsTotal = new Counter({
  name: 'http_requests_total',
  help: 'Total HTTP requests handled by the NestJS backend',
  labelNames: ['method', 'route', 'status_code'] as const,
  registers: [registry],
});

export const httpRequestDuration = new Histogram({
  name: 'http_request_duration_seconds',
  help: 'HTTP request latency in seconds',
  labelNames: ['method', 'route', 'status_code'] as const,
  buckets: [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5],
  registers: [registry],
});
