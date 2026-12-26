# Week 6 — Canary Deployments & Final Platform

A complete, reproducible delivery platform for two microservices (NestJS API + Angular UI) on Kubernetes.
You push code. The rest is automatic: CI builds it, ArgoCD deploys it, Argo Rollouts sends it 10 % of the traffic, and Prometheus decides if it goes to 100 % or gets rolled back.

New this week, on top of Week 5:

- **Automated canary releases** of the backend with **Argo Rollouts**: 10 % → 25 % → 50 % → 100 %, split by Istio
- **Metric-driven decisions**: error rate, p95 latency and traffic volume from Prometheus, checked every 20 s
- **Automated rollback**, with a documented procedure: [`docs/CANARY.md`](docs/CANARY.md)
- **One-command setup** with pinned versions: [`scripts/bootstrap.sh`](scripts/bootstrap.sh)
- **An end-to-end test** that follows a commit through the whole pipeline: [`scripts/e2e-test.sh`](scripts/e2e-test.sh)

## Architecture

```mermaid
flowchart LR
    dev([Developer]) -->|git push| gh[(GitHub repo)]
    gh --> ci["GitHub Actions<br/>lint, test, build"]
    ci -->|push image sha-xxxxxxx| ghcr[(GHCR)]
    ci -->|commit new tag| gh

    subgraph k8s["Minikube cluster"]
        argocd["ArgoCD<br/>ns: argocd"]
        rollouts["Argo Rollouts<br/>ns: argo-rollouts"]
        kong["Kong gateway<br/>ns: kong"]
        subgraph ms["ns: microservices (Istio STRICT mTLS)"]
            fe["frontend<br/>Angular + Nginx"]
            vs{{"VirtualService<br/>weights"}}
            stable["backend stable<br/>NestJS"]
            canary["backend canary<br/>NestJS"]
        end
        subgraph mon["ns: monitoring"]
            prom["Prometheus"]
            graf["Grafana"]
            am["Alertmanager"]
        end
    end

    argocd -->|polls every 60s| gh
    argocd -->|deploys the Helm chart| ms
    user([User]) --> kong
    kong -->|"/"| fe
    kong -->|"/api: key + rate limit"| vs
    fe -->|"/api"| vs
    vs -->|90%| stable
    vs -->|10%| canary
    ms -->|metrics| prom
    rollouts -->|queries| prom
    rollouts -->|sets weights| vs
    prom --> graf
    prom --> am --> slack([Slack])
```

What happens to one commit:

```mermaid
sequenceDiagram
    actor Dev as Developer
    participant CI as GitHub Actions
    participant Git as Git (values.yaml)
    participant CD as ArgoCD
    participant AR as Argo Rollouts
    participant I as Istio
    participant P as Prometheus
    Dev->>CI: git push
    CI->>CI: lint, test, build and push images
    CI->>Git: commit tag sha-xxxxxxx
    CD->>Git: poll (60 s)
    CD->>AR: apply the Rollout with the new image
    AR->>AR: start one canary pod, wait until Ready
    AR->>I: canary 10 %
    loop every 20 s
        AR->>P: error rate, p95, requests/s of the canary?
    end
    alt healthy
        AR->>I: 25 %, 50 %, then 100 %
    else 3 bad measurements
        AR->>I: 0 % (abort), all traffic on the old version
        P-->>Dev: Slack: CanaryAborted
    end
```

| Layer | Tool | Since |
|---|---|---|
| Services, images | NestJS 11, Angular 20 + Nginx, multi-stage non-root Docker images | Week 1 |
| Packaging, mesh | Helm, Istio (strict mTLS) | Week 2 |
| Gateway, CI | Kong (routing, API key, rate limit), GitHub Actions | Week 3 |
| GitOps | ArgoCD | Week 4 |
| Observability | Prometheus, Grafana, Alertmanager → Slack | Week 5 |
| Progressive delivery | Argo Rollouts | **Week 6** |

---

## Setup from scratch

### Prerequisites

- Docker, `minikube`, `kubectl`, `helm`, Git. On Windows, run the scripts in **Git Bash**
- **10 GB of free RAM** and 4 CPUs for Minikube
- The Argo Rollouts `kubectl` plugin (to watch and control canaries). Download the file for your OS from the [v1.11.0 release](https://github.com/argoproj/argo-rollouts/releases/tag/v1.11.0), rename it to `kubectl-argo-rollouts` (`kubectl-argo-rollouts.exe` on Windows) and put it in a folder on your `PATH`. Check: `kubectl argo rollouts version`
- GitHub: the two GHCR packages are **public**, and **Settings → Actions → General → Workflow permissions** is *Read and write*
- A Slack incoming-webhook URL (optional, for notifications)

> **Using a fork?** Change `repoURL` in `argocd/application.yaml`, both `image.repository` values and `runbookBaseUrl` in `helm/microservices/values.yaml`.

### Option A: one command

```bash
SLACK_WEBHOOK_URL=https://hooks.slack.com/services/XXX/YYY/ZZZ ./Week6/scripts/bootstrap.sh
```

It creates the cluster, installs everything in the right order, lets ArgoCD deploy the app from Git, and starts the load generator. It's safe to run again if something times out. All versions are in [`scripts/versions.env`](scripts/versions.env).

Wait about 2 minutes for the first metrics, then check every part:

```bash
./Week6/scripts/e2e-test.sh verify
```

**To prove it's reproducible**, delete the cluster and run it again (or build a second one next to it with `MINIKUBE_PROFILE=week6-test`, if you have the memory):

```bash
minikube delete
./Week6/scripts/bootstrap.sh && sleep 120 && ./Week6/scripts/e2e-test.sh verify
```

### Option B: step by step

The same steps by hand. Run from the repo root, with `source Week6/scripts/versions.env` first.

**1. Cluster**

```bash
minikube start --kubernetes-version=$KUBERNETES_VERSION --memory=10240 --cpus=4
```

**2. Istio, and the namespaces that belong to the mesh**

```bash
helm repo add istio https://istio-release.storage.googleapis.com/charts
helm repo add kong https://charts.konghq.com
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update

kubectl create namespace istio-system
helm install istio-base istio/base -n istio-system --version $ISTIO_VERSION --set defaultRevision=default
helm install istiod istio/istiod -n istio-system --version $ISTIO_VERSION --wait

for ns in microservices kong; do
  kubectl create namespace $ns
  kubectl label namespace $ns istio-injection=enabled
done
```

**3. Kong**

```bash
helm install kong kong/ingress -n kong --version $KONG_CHART_VERSION --wait
```

**4. Prometheus, Grafana, Alertmanager**

```bash
kubectl create namespace monitoring
kubectl create secret generic alertmanager-slack -n monitoring \
  --from-literal=slack-webhook-url=https://hooks.slack.com/services/XXX/YYY/ZZZ
helm install monitoring prometheus-community/kube-prometheus-stack -n monitoring \
  --version $KUBE_PROMETHEUS_STACK_VERSION \
  -f Week6/monitoring/kube-prometheus-stack-values.yaml --wait --timeout 15m
```

**5. Argo Rollouts**

```bash
kubectl create namespace argo-rollouts
kubectl apply -n argo-rollouts --server-side \
  -f https://github.com/argoproj/argo-rollouts/releases/download/$ARGO_ROLLOUTS_VERSION/install.yaml
```

**6. ArgoCD**

```bash
kubectl create namespace argocd
kubectl apply -n argocd --server-side --force-conflicts \
  -f https://raw.githubusercontent.com/argoproj/argo-cd/$ARGOCD_VERSION/manifests/install.yaml
kubectl patch configmap argocd-cm -n argocd --patch-file Week6/argocd/argocd-cm-patch.yaml
kubectl create secret generic argocd-notifications-secret -n argocd \
  --from-literal=slack-webhook-url=https://hooks.slack.com/services/XXX/YYY/ZZZ \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl apply --server-side --force-conflicts -f Week6/argocd/notifications-cm.yaml
kubectl rollout restart statefulset/argocd-application-controller -n argocd
```

**7. The application**

```bash
kubectl apply -f Week6/argocd/application.yaml
kubectl apply -f Week6/kong/consumer.yaml
kubectl get application microservices -n argocd -w     # wait for Synced / Healthy
```

**8. Traffic**

```bash
kubectl apply -f Week6/load/load-generator.yaml
```

### Upgrading a running Week 5 cluster

1. Copy `Week6/` and `.github/workflows/ci.yml` into the repo and push. Wait for CI, then `git pull`.
2. Install Argo Rollouts (step 5) and patch `argocd-cm` (the `kubectl patch` line of step 6).
3. Run steps 7 and 8.

ArgoCD replaces the backend `Deployment` with a `Rollout`. The first version is deployed directly, without canary steps, because there's no older version to compare it with.

### Open the UIs

Each in its own terminal:

| UI | Command | Address |
|---|---|---|
| App through Kong | `kubectl port-forward -n kong svc/kong-gateway-proxy 8080:80` | http://localhost:8080 |
| Grafana | `kubectl port-forward -n monitoring svc/monitoring-grafana 3000:80` | http://localhost:3000 |
| Prometheus | `kubectl port-forward -n monitoring svc/monitoring-kube-prometheus-prometheus 9090:9090` | http://localhost:9090 |
| ArgoCD | `kubectl port-forward -n argocd svc/argocd-server 8081:443` | https://localhost:8081 |
| Argo Rollouts | `kubectl argo rollouts dashboard -n microservices` | http://localhost:3100 |

Passwords (user `admin`):

```bash
kubectl get secret -n monitoring monitoring-grafana -o jsonpath="{.data.admin-password}" | base64 -d; echo
kubectl get secret -n argocd argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d; echo
```

---

## End-to-end test

**push code → CI builds → ArgoCD deploys → Kong routes → Prometheus monitors**

1. Change something in the backend, for example `version: '1.2.1'` in `Week6/services/backend/src/app.controller.ts`.
2. Push it, and start the test right away:
   ```bash
   git add Week6 && git commit -m "feat(backend): version 1.2.1" && git push origin master
   ./Week6/scripts/e2e-test.sh
   ```
3. Watch the canary in a second terminal: `kubectl argo rollouts get rollout backend -n microservices --watch`

The script waits for each stage, then checks it:

| Stage | Checked |
|---|---|
| CI builds | The GitHub Actions run of this commit succeeded, and the tag `sha-<commit>` is in Git |
| ArgoCD deploys | Synced, Healthy, on the latest revision, both images have the new tag |
| Canary | Every weight change is printed; the rollout ends Healthy |
| Kong routes | UI `200`, API without key `401`, API with key answers from the **new** release |
| Prometheus monitors | Targets up, request rates above 0 for both services, no firing alerts |

Then test the other direction, the automated rollback: [docs/CANARY.md → Test the automated rollback](docs/CANARY.md#test-the-automated-rollback).

Results of my runs:

| Date | Test | Commit | CI | ArgoCD + canary | Result |
|---|---|---|---|---|---|
| | Good release | | | | |
| | Bad release (errors) | | — | | |
| | Bad release (latency) | | — | | |
| | Rebuild from scratch | — | — | | |

## Screenshots

Saved in `Week6/Week6_screenshots/`:

| File | What it shows |
|---|---|
| `01_bootstrap_done.png` | End of `bootstrap.sh`, all pods running |
| `02_e2e_test.png` | `e2e-test.sh`: all checks passed |
| `03_ci_run.png` | The GitHub Actions run (3 stages) |
| `04_argocd_app.png` | ArgoCD: Synced / Healthy, with the Rollout in the tree |
| `05_canary_progress.png` | `kubectl argo rollouts get rollout backend`: paused at 25 % or 50 %, AnalysisRun running |
| `06_grafana_canary.png` | Grafana, row *Canary release*: traffic split of a good release |
| `07_canary_aborted.png` | The same command after a bad release: Degraded, AnalysisRun failed |
| `08_grafana_rollback.png` | Grafana: canary error rate above the red line, traffic back to 0 % |
| `09_slack_canary_aborted.png` | The Slack message |
| `10_kong_api.png` | `curl -H "apikey: ..." localhost:8080/api/info` with `release` and `pod` |

---

## Project structure

```text
.github/workflows/ci.yml          lint, test, build, push images, commit the new tag
Week6/
├── scripts/
│   ├── bootstrap.sh              the whole platform from an empty machine
│   ├── versions.env              every pinned version
│   └── e2e-test.sh               follows a commit through the pipeline
├── services/                     backend (NestJS) and frontend (Angular)
├── helm/microservices/           the chart ArgoCD deploys
│   ├── values.yaml               images, canary steps, thresholds, alerts
│   ├── dashboards/               Grafana dashboard as code
│   └── templates/
│       ├── backend-rollout.yaml      Rollout (was a Deployment until Week 5)
│       ├── backend-service.yaml      backend, backend-stable, backend-canary
│       ├── virtual-service.yaml      the traffic split
│       ├── analysis-template.yaml    the Prometheus checks
│       └── ...                       frontend, Kong, Istio, monitoring
├── argocd/                       Application, notifications, settings
├── kong/                         API consumer, gateway test
├── monitoring/                   values for kube-prometheus-stack
├── load/
│   ├── load-generator.yaml       ~35 req/s of steady traffic
│   ├── canary-demo.sh            prepare a good or bad release, watch a canary
│   └── chaos.sh                  break the running version, to test the alerts
└── docs/
    ├── CANARY.md                 how canaries work, rollback procedure
    └── RUNBOOK.md                what to do for each alert
```

## Configuration (new keys in `values.yaml`)

| Key | Default | Description |
|---|---|---|
| `backend.canary.steps` | 10, 25, 50 % | Argo Rollouts steps: weights and pauses |
| `backend.canary.analysis.startingStep` | `2` | Step (0-based) where the checks start |
| `backend.canary.analysis.interval` / `.window` | `20s` / `1m` | How often to measure, and over which period |
| `backend.canary.analysis.maxErrorPercent` | `5` | Highest accepted share of failed requests |
| `backend.canary.analysis.maxP95Ms` | `500` | Highest accepted p95 latency |
| `backend.canary.analysis.minRps` | `0.2` | Less canary traffic than this pauses the rollout |
| `backend.canary.analysis.failureLimit` | `2` | Bad measurements allowed per metric. The third one aborts |
| `backend.canary.progressDeadlineSeconds` | `300` | A canary pod that isn't Ready by then is aborted |
| `backend.canary.rollbackWindowRevisions` | `2` | Going back to one of the last 2 versions skips the canary steps |
| `backend.fault.errorPercent` / `.latencyMs` | `0` / `0` | Simulated bad release, for tests |

The keys from earlier weeks are described in the comments of `values.yaml`.

## Troubleshooting

| Problem | Fix |
|---|---|
| ArgoCD: `no matches for kind "Rollout"` | Install Argo Rollouts (step 5), then click **Refresh** |
| Rollout is `Paused`, analysis *Inconclusive* | The canary gets too little traffic. Start the load generator, then `kubectl argo rollouts promote backend -n microservices` |
| Every canary is aborted, message `metric "..." assessed Error` | Argo Rollouts can't reach Prometheus. Check `backend.canary.analysis.prometheusUrl`, and that the Helm release is called `monitoring` |
| A canary is aborted although the code is fine | Is `chaos.sh` running? Its requests also reach the canary. Otherwise look at the values: `kubectl describe analysisrun -n microservices` |
| Bad release isn't bad: `errorPercent: 50` but no errors | The image is older than Week 6. Wait for CI and `git pull`, then try again |
| Weights jump back to 100/0 in the middle of a canary | The `ignoreDifferences` part of `argocd/application.yaml` isn't applied: run step 7 again |
| ArgoCD app is `Degraded` | A canary was aborted. This is correct until you revert: [docs/CANARY.md](docs/CANARY.md#rollback-procedure) |
| ArgoCD app is `Suspended` | A canary is in a pause step. Normal |
| `chart ... version not found` in `bootstrap.sh` | See the published versions with `helm search repo <chart> --versions` and update `scripts/versions.env` |
| `e2e-test.sh`: "no run yet" | The commit isn't pushed, or changes nothing in `Week6/services/`. `verify` works without a CI run |
| Pods `Pending` | Not enough memory: `minikube delete`, then start with `--memory=10240` |

One image has a moving tag: `fortio/fortio:latest_release` in the load generator. It's a test tool and not part of the app.

## Clean up

```bash
kubectl delete -f Week6/load/load-generator.yaml      # stop only the traffic
minikube delete                                       # remove everything
```
