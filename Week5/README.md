# Week 5 — Observability & Alerting (Prometheus, Grafana, Alertmanager)

Builds on Week 4 (NestJS + Angular on Minikube, Helm, Istio strict mTLS, Kong, GitHub Actions CI, ArgoCD GitOps) and adds:

- **kube-prometheus-stack installed with Helm**: Prometheus, Alertmanager, Grafana, kube-state-metrics, node-exporter
- **Application metrics** in the NestJS backend (`/metrics`, prom-client): request count and latency per route
- **A Grafana dashboard provisioned as code**: request rate, error rate, latency (plus backend, pod and alert panels), stored as JSON in Git and deployed by ArgoCD
- **5 alert rules** (`PrometheusRule`): HighLatency, HighErrorRate, PodCrashLooping, ServiceDown, HighMemoryUsage
- **Alertmanager → Slack** notifications (firing and resolved)
- **A runbook** ([`docs/RUNBOOK.md`](docs/RUNBOOK.md)), a **load generator**, and a **chaos script** that triggers each alert on purpose

> **New cluster?** Follow [`SETUP_FROM_SCRATCH.md`](SETUP_FROM_SCRATCH.md): every command from an empty Minikube to alerts in Slack.

```text
                       namespace: microservices (Istio STRICT mTLS)
 ┌──────────────────────────────────────────────────────────────────────────────┐
 │ load-generator ──mTLS──► frontend [nginx + istio-proxy] ──mTLS──► backend [nestjs + istio-proxy]
 │  (fortio)       ──mTLS─────────────────────────────────────────►    │ /metrics (prom-client)
 │                                                                     ▼
 │                 istio-proxy :15020/stats/prometheus = Envoy istio_* metrics + app metrics (merged)
 │  PodMonitor ───────────────────────────────┐   PrometheusRule (5 alerts)   ConfigMap grafana_dashboard=1
 └────────────────────────────────────────────┼──────────────┼───────────────────────────┼──────────┘
                                   scrape 15s ▼              ▼ evaluate                  ▼ sidecar loads JSON
 namespace: monitoring        ┌────────────────────────────────────┐            ┌──────────────┐
 (helm: kube-prometheus-stack)│ Prometheus ◄── kube-state-metrics  │──query────►│   Grafana    │
                              │     │          node-exporter, kubelet│          └──────────────┘
                              └─────┼──────────────────────────────┘
                                    ▼ firing alerts
                              Alertmanager ──► Slack (#alerts) with a runbook link
```

**Why scrape port 15020?** The `microservices` namespace only accepts mTLS, and Prometheus has no sidecar. Istio's *metrics merging* fixes this. The backend pod has `prometheus.io/*` annotations. Istio rewrites them to its own agent port **15020**. That port is served by the Istio agent itself, **outside** mTLS, and returns Envoy's `istio_*` metrics together with the app's `/metrics`. So one plain-HTTP scrape per pod gives us everything, and STRICT mTLS stays on.

**Where each signal comes from:**

| Signal | Metric | Source |
|---|---|---|
| Request rate | `istio_requests_total` | Istio sidecar (both services) |
| Error rate | `istio_requests_total{response_code=~"5.."}` | Istio sidecar |
| Latency | `istio_request_duration_milliseconds_bucket` | Istio sidecar |
| Backend per route | `http_requests_total`, `http_request_duration_seconds` | NestJS app (prom-client) |
| Node.js internals | `nodejs_eventloop_lag_*`, `nodejs_heap_*` | NestJS app (prom-client defaults) |
| Restarts, replicas | `kube_pod_container_status_restarts_total`, `kube_deployment_status_replicas_available` | kube-state-metrics |
| CPU / memory | `container_cpu_usage_seconds_total`, `container_memory_working_set_bytes` | kubelet / cAdvisor |

## What's new compared with Week 4

| File | Purpose |
|---|---|
| `monitoring/kube-prometheus-stack-values.yaml` | Helm values: Minikube tweaks, selectors, Grafana dashboard sidecar, **Alertmanager routes + Slack receiver** |
| `services/backend/src/metrics/*` | prom-client registry, middleware (count + latency per route), `GET /metrics`, tests |
| `services/backend/src/chaos/chaos.controller.ts` | `/simulate/error`, `/simulate/slow?ms=`, `/simulate/crash`. Only active with `CHAOS_ENABLED=true` |
| `helm/microservices/templates/pod-monitor.yaml` | `PodMonitor`: scrape the Istio sidecars on `:15020/stats/prometheus` |
| `helm/microservices/templates/prometheus-rules.yaml` | `PrometheusRule`: the 5 alerts, thresholds from `values.yaml` |
| `helm/microservices/templates/grafana-dashboard.yaml` | `ConfigMap` (label `grafana_dashboard: "1"`) built from `dashboards/*.json` |
| `helm/microservices/dashboards/microservices-overview.json` | **The dashboard, as code** |
| `helm/microservices/templates/backend-deployment.yaml` | `prometheus.io/*` pod annotations + `CHAOS_ENABLED` env |
| `helm/microservices/values.yaml` | New `backend.metrics`, `backend.chaos` and `monitoring:` sections |
| `load/load-generator.yaml` | fortio Deployment inside the mesh, ~35 req/s of steady traffic |
| `load/chaos.sh` | Triggers each alert on purpose, and shows alert status |
| `docs/RUNBOOK.md` | What each alert means and how to respond. Linked from every Slack message |
| `argocd/application.yaml` | Path changed to `Week5/helm/microservices` |

---

## Prerequisites

- The Week 4 setup running: Minikube, Istio, Kong, ArgoCD (Week 4 README, steps 1–6)
- A Slack incoming-webhook URL (the one from Week 4 works). No Slack? Use a free URL from https://webhook.site
- More memory. The monitoring stack adds about 1.5 GB on top of Istio + Kong + ArgoCD. **8 GB is the minimum, 10 GB is better.** Minikube can't grow an existing cluster: `minikube delete` then `minikube start --memory=10240 --cpus=4`, and repeat the Week 4 setup.
  Tight on memory? ArgoCD's Dex and ApplicationSet controllers aren't used:
  `kubectl scale deploy argocd-dex-server argocd-applicationset-controller -n argocd --replicas=0`

---

## Step-by-step

### 1. Point CI at Week 5 and push

The pipeline at the repo root still builds `Week4/services`. Switch it to Week 5 (paths, build context and the `values.yaml` the bot updates):

```bash
sed -i 's/Week4/Week5/g' .github/workflows/ci.yml
git diff .github/workflows/ci.yml          # check: only paths changed
git add Week5 .github
git commit -m "Week 5: observability and alerting"
git push origin master
```

Wait for **Actions** (lint-test → build-push → update-manifests). The new backend image has `/metrics` and the chaos endpoints. The bot writes its `sha-` tag into `Week5/helm/microservices/values.yaml`. Then:

```bash
git pull
```

Run the backend checks locally if you like: `cd Week5/services/backend && npm ci && npm run lint && npm test && npm run build`. There are 6 tests, including the metrics and chaos endpoints.

### 2. Create the Slack secret for Alertmanager

The webhook URL stays out of Git. Alertmanager reads it from this Secret, so create it **before** installing the stack:

```bash
kubectl create namespace monitoring
kubectl create secret generic alertmanager-slack -n monitoring \
  --from-literal=slack-webhook-url=https://hooks.slack.com/services/XXX/YYY/ZZZ
```

> Don't label `monitoring` with `istio-injection`. Prometheus scrapes port 15020, which works without a sidecar.

### 3. Install Prometheus + Grafana + Alertmanager with Helm

```bash
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update

helm install monitoring prometheus-community/kube-prometheus-stack \
  -n monitoring -f Week5/monitoring/kube-prometheus-stack-values.yaml --wait --timeout 10m

kubectl get pods -n monitoring
```

Expected (all `Running`): `monitoring-grafana-…` (3/3), `monitoring-kube-prometheus-operator-…`, `monitoring-kube-state-metrics-…`, `monitoring-prometheus-node-exporter-…`, `prometheus-monitoring-kube-prometheus-prometheus-0` (2/2), `alertmanager-monitoring-kube-prometheus-alertmanager-0` (2/2).

This also installs the CRDs (`PodMonitor`, `PrometheusRule`, …) that the microservices chart needs.

### 4. Point ArgoCD at Week 5

```bash
kubectl apply -f Week5/argocd/application.yaml
kubectl get application microservices -n argocd -w     # wait for Synced / Healthy
kubectl apply -f Week5/kong/consumer.yaml
```

The Application keeps its name, so ArgoCD switches the source path from `Week4/…` to `Week5/…`. It updates the existing resources and adds the new ones: `PodMonitor`, `PrometheusRule` and the dashboard `ConfigMap`.

```bash
kubectl get podmonitor,prometheusrule,configmap -n microservices
kubectl get pods -n microservices        # 2/2 each, backend image = the new sha- tag
```

### 5. Check that Prometheus scrapes the services

```bash
kubectl port-forward -n monitoring svc/monitoring-kube-prometheus-prometheus 9090:9090
```

- http://localhost:9090/targets: `podMonitor/microservices/istio-sidecars/0` shows the backend, frontend and Kong pods as **UP**.
- http://localhost:9090/alerts: the 5 rules in `microservices.golden-signals` and `microservices.pods`, all *Inactive*.
- Try these queries in **Graph**: `http_requests_total`, `istio_requests_total{reporter="destination"}`.

> `istio_requests_total` only appears once traffic **goes through the sidecars**. A `kubectl port-forward` to a pod bypasses the sidecar. That's why the load generator runs inside the mesh (step 7).

### 6. Open Grafana

```bash
kubectl port-forward -n monitoring svc/monitoring-grafana 3000:80
kubectl get secret -n monitoring monitoring-grafana -o jsonpath="{.data.admin-password}" | base64 -d; echo
```

Open http://localhost:3000 and log in as `admin` with that password. Go to **Dashboards → Microservices → Microservices — Golden Signals**.

| Row | Panels |
|---|---|
| Golden signals | Request rate · Error rate (5xx %) · Latency p95 · Firing alerts (stats), then rate by service, requests by response code, error % by service (red line = alert threshold), latency p50/p95/p99 (red line = 500 ms) |
| Backend (prom-client) | Requests by route and status · p95 latency by route · event loop lag · heap used |
| Pods | CPU · memory vs. limit · restarts in the last 10 min (red line = 3) |
| Active alerts | Table of `ALERTS` (pending in orange, firing in red). Red annotations on graphs mark alert periods |

The `Service` drop-down filters the Istio panels (`backend`, `frontend`, or both).

### 7. Generate load and take the screenshots

```bash
kubectl apply -f Week5/load/load-generator.yaml
kubectl get pods -n microservices -l app=load-generator    # 5/5 (4 fortio containers + istio-proxy)
```

About 35 req/s: backend `/health` 15, `/info` 5, frontend `/` 10, and frontend `/api/info` 5 (goes nginx → backend). Wait 2–3 minutes so the graphs fill, then take the screenshots listed in [Screenshots](#screenshots).

### 8. Trigger the alerts on purpose

Read [`docs/RUNBOOK.md`](docs/RUNBOOK.md) first. Then, with the load generator running:

```bash
./Week5/load/chaos.sh errors     # ~30% of backend requests → 500   ⇒ HighErrorRate   (FIRING after ~3 min)
./Week5/load/chaos.sh latency    # 1.5 s responses                   ⇒ HighLatency     (FIRING after ~3 min)
./Week5/load/chaos.sh crash      # backend exits 4 times             ⇒ PodCrashLooping (FIRING after ~2 min)
./Week5/load/chaos.sh down       # backend scaled to 0               ⇒ ServiceDown     (FIRING after ~1.5 min)
./Week5/load/chaos.sh status     # current alerts, from Alertmanager
```

Run one at a time and watch:

1. Grafana: the panel goes over the red line, and *Firing alerts* turns red.
2. Prometheus `/alerts`: **Inactive → Pending → Firing**.
3. Alertmanager (`kubectl port-forward -n monitoring svc/monitoring-kube-prometheus-alertmanager 9093:9093` → http://localhost:9093): the alert appears.
4. Slack: a red message with summary, description and **runbook link**. A green `RESOLVED` follows a few minutes after the test ends.

Write the timings into the test log table at the end of the runbook.

`down` turns ArgoCD self-heal off while it runs (otherwise ArgoCD would scale the backend back up within seconds), then turns it back on.

### 9. Dashboards as code: changing the dashboard

Don't edit the dashboard in the Grafana UI. Changes made there are lost when the ConfigMap is reloaded. Instead:

1. Edit in the UI if it helps, then **Share → Export → Save to file** (leave "Export for sharing externally" off).
2. Replace `Week5/helm/microservices/dashboards/microservices-overview.json` with the exported file (keep `"uid": "microservices-overview"`).
3. Commit and push. ArgoCD updates the ConfigMap, and the Grafana sidecar reloads it within about a minute.

Every `*.json` file in `dashboards/` becomes a dashboard. You can add more files the same way.

---

## Configuration (`values.yaml`, new keys)

| Key | Default | Description |
|---|---|---|
| `backend.metrics.enabled` / `.path` | `true` / `/metrics` | Adds the `prometheus.io/*` annotations for Istio metrics merging |
| `backend.chaos.enabled` | `true` | Enables `/simulate/*`. **Set `false` in any real environment** |
| `monitoring.enabled` | `true` | PodMonitor + rules + dashboard (needs kube-prometheus-stack CRDs) |
| `monitoring.scrapeNamespaces` | `[microservices, kong]` | Namespaces whose sidecars are scraped |
| `monitoring.grafanaDashboard.folder` | `Microservices` | Grafana folder |
| `monitoring.alerts.highLatency.p95Ms` / `.for` | `500` / `2m` | HighLatency threshold |
| `monitoring.alerts.highErrorRate.percent` / `.minRps` / `.for` | `5` / `0.1` / `2m` | HighErrorRate threshold |
| `monitoring.alerts.podCrashLooping.restarts` / `.window` | `3` / `10m` | PodCrashLooping threshold |
| `monitoring.alerts.serviceDown.for` | `1m` | ServiceDown delay |
| `monitoring.alerts.highMemory.percent` / `.for` | `90` / `5m` | HighMemoryUsage threshold |
| `monitoring.alerts.runbookBaseUrl` | GitHub URL of `docs/RUNBOOK.md` | Base of the `runbook_url` in every alert |

Alertmanager routing (in `monitoring/kube-prometheus-stack-values.yaml`): everything goes to `slack`, except `Watchdog`, `InfoInhibitor` and `severity=info` alerts, which go to `null`. Alerts are grouped by `alertname` and `namespace`. Updates are sent every 2 min while something changes, and a reminder every 1 h while still firing. To change it: edit the file, then run `helm upgrade monitoring prometheus-community/kube-prometheus-stack -n monitoring -f Week5/monitoring/kube-prometheus-stack-values.yaml`.

## Screenshots

Save to `Week5/Week5_screenshots/`:

| File | What it shows |
|---|---|
| `01_monitoring_pods.png` | `kubectl get pods -n monitoring` all Running |
| `02_prometheus_targets.png` | Prometheus `/targets`: `istio-sidecars` targets UP |
| `03_dashboard_under_load.png` | Golden Signals dashboard with the load generator running (rate, error %, latency) |
| `04_dashboard_backend_pods.png` | Backend and Pods rows under load |
| `05_prometheus_alert_pending.png` / `06_…_firing.png` | An alert going Pending → Firing |
| `07_dashboard_during_incident.png` | Dashboard during `chaos.sh errors` (error % above the red line, *Firing alerts* = 1) |
| `08_alertmanager_ui.png` | Alertmanager UI with the firing alert |
| `09_slack_firing.png` / `10_slack_resolved.png` | Slack messages: firing (with runbook link) and resolved |
| `11_pod_crashloop.png` | `kubectl get pods` showing restarts + PodCrashLooping firing |

## Troubleshooting

| Problem | Fix |
|---|---|
| ArgoCD: `no matches for kind "PodMonitor"` / `"PrometheusRule"` | Install kube-prometheus-stack (step 3) before pointing ArgoCD at Week 5 |
| `alertmanager-…-0` stuck in `ContainerCreating` | Secret `alertmanager-slack` is missing in `monitoring` (step 2). Create it, then delete the pod |
| Targets missing in Prometheus `/targets` | Check the values file was used (`helm get values monitoring -n monitoring` shows `podMonitorSelectorNilUsesHelmValues: false`) and that the pods are 2/2 |
| Target UP but no `http_requests_total` | The backend still runs the Week 4 image (no `/metrics`). Wait for CI and `git pull`, or check the tag: `kubectl get deploy backend -n microservices -o jsonpath="{..image}"` |
| No `istio_requests_total` | No traffic through the sidecars yet. Start the load generator (step 7) |
| Dashboard doesn't appear in Grafana | `kubectl get cm -n microservices -l grafana_dashboard=1`, then `kubectl logs -n monitoring deploy/monitoring-grafana -c grafana-sc-dashboard` |
| Panels show "No data" | Top-left **Data source** must be *Prometheus*. Some panels need a few minutes of traffic before `rate()` has data |
| Alert FIRING in Prometheus but no Slack message | `kubectl logs -n monitoring alertmanager-monitoring-kube-prometheus-alertmanager-0 -c alertmanager`. The Secret key must be `slack-webhook-url` |
| Slack gets messages about other alerts (e.g. `KubeMemoryOvercommit`) | These are default kube-prometheus rules reacting to a tight Minikube. Silence them in the Alertmanager UI (**New Silence**), or give Minikube more memory |
| `chaos.sh` says `/usr/bin/fortio: no such file` in Git Bash | The script sets `MSYS_NO_PATHCONV=1`. Run it with `bash`, not `sh` |
| `chaos.sh crash`: PodCrashLooping doesn't resolve | Expected: restarts must leave the 10-minute window. It resolves about 10 min after the last crash |
| Pods `Pending` in `monitoring` | Not enough memory: see Prerequisites |

## Clean up

```bash
kubectl delete -f Week5/load/load-generator.yaml
helm uninstall monitoring -n monitoring
kubectl delete namespace monitoring
# CRDs stay after uninstall; to remove them too:
kubectl get crd -o name | grep monitoring.coreos.com | xargs kubectl delete
```

The rest is as in Week 4 (`kubectl delete -f Week5/argocd/application.yaml`, `minikube delete`).
