Week1 # NestJS + Angular Microservices (Docker)

Two independently built and deployed services, orchestrated with Docker Compose:

- **Backend** (`services/backend`): NestJS 11 API on port `3000`, exposing `/health` and `/info`.
- **Frontend** (`services/frontend`): Angular 20 app served by Nginx on port `4200`. Nginx also has its own `/health` and `/info` and reverse-proxies `/api/*` to the backend.

Both images use multi-stage Alpine builds, run as a **non-root user (UID `1001`)**, and include a Docker `HEALTHCHECK`.

## Architecture

```text
Browser ──► localhost:4200 ──► angular-frontend (Nginx :8080)
                                  ├─ /          → Angular app
                                  ├─ /health    → Nginx JSON
                                  ├─ /info      → Nginx JSON
                                  └─ /api/*  ──► nestjs-backend (NestJS :3000)
```

Nginx strips the `/api/` prefix before forwarding (`/api/health` → `http://backend:3000/health`):

```nginx
location /api/ {
    proxy_pass http://backend:3000/;
}
```

The containers share the `app-network` bridge network and reach each other by service name (`backend`), not `localhost`.

## Project Structure

```text
.
├── compose.yaml
└── services/
    ├── backend/      # NestJS API + Dockerfile
    └── frontend/     # Angular app + nginx.conf + Dockerfile
```

## Run with Docker Compose

```bash
docker compose up -d --build   # build and start
docker compose ps              # check status (wait for "healthy")
docker compose logs -f         # follow logs
docker compose down            # stop and remove
```

Open **http://localhost:4200**.

Rebuild one service after changes: `docker compose up -d --build backend` (or `frontend`).

<details>
<summary>Run without Compose</summary>

```bash
docker build -t backend-image  ./services/backend
docker build -t frontend-image ./services/frontend

docker network create app-network
docker run -d --name nestjs-backend   --network app-network --network-alias backend -p 3000:3000 backend-image
docker run -d --name angular-frontend --network app-network -p 4200:8080 frontend-image
```

`--network-alias backend` is required because Nginx proxies to `http://backend:3000`.
</details>

<details>
<summary>Local development (without Docker)</summary>

```bash
cd services/backend  && npm install && npm run start:dev   # http://localhost:3000
cd services/frontend && npm install && npm start           # http://localhost:4200
```

`proxy.conf.json` forwards `/api/*` to the backend during `ng serve`.
</details>

## Endpoints

| URL | Served by | Response |
|---|---|---|
| http://localhost:4200 | Nginx | Angular status dashboard |
| http://localhost:4200/health | Nginx | `{"status":"ok","service":"frontend","framework":"Angular"}` |
| http://localhost:4200/info | Nginx | `{"service":"frontend","framework":"Angular","version":"1.0.0"}` |
| http://localhost:4200/api/health | NestJS via proxy | Backend `/health` |
| http://localhost:4200/api/info | NestJS via proxy | Backend `/info` |
| http://localhost:3000/health | NestJS | `{"status":"ok","service":"backend","timestamp":"…"}` |
| http://localhost:3000/info | NestJS | `{"service":"backend","framework":"NestJS","runtime":"v22.x","timestamp":"…"}` |

## Verify

```bash
curl http://localhost:4200/api/health   # must return the backend response

docker inspect --format='{{.Config.User}}' nestjs-backend            # 1001
docker inspect --format='{{.State.Health.Status}}' angular-frontend  # healthy
```

## Troubleshooting

| Problem | Fix |
|---|---|
| Port already in use | Change the host port in `compose.yaml`, e.g. `"4201:8080"` |
| `/api/*` returns 502 | Backend is down: check `docker compose logs backend` |
| `host not found in upstream "backend"` | Start the backend first; without Compose, add `--network-alias backend` |
| Changes not applied | Rebuild: `docker compose up -d --build <service>` |

## Tech Stack

NestJS 11 · Angular 20 · Node.js 22 · Nginx 1.28 · Docker Compose · Alpine Linux


---

Week2 # NestJS + Angular Microservices — Kubernetes, Helm & Istio mTLS 

Two microservices from Week 1, deployed to a local Kubernetes cluster with a parameterized Helm chart, meshed with **Istio**, and secured with **strict mTLS**.

| Service | Tech | Container port | Kubernetes Service |
|---|---|---|---|
| Backend | NestJS 11 (Node 22) | `3000` | `backend:3000` |
| Frontend | Angular 20 + Nginx 1.28 | `8080` | `frontend-service:80` |

Nginx serves the Angular app and proxies `/api/*` to `http://backend:3000`. Both containers run as non-root (UID `1001`).

```text
Browser ─► port-forward :4200 ─► frontend-service ─► [frontend pod: nginx + istio-proxy]
                                                              │  mTLS (STRICT)
                                                              ▼
                                       backend ─► [backend pod: nestjs + istio-proxy]
```

## Project Structure

```text
.
├── compose.yaml                     # Week 1: run with Docker Compose
├── services/
│   ├── backend/                     # NestJS API + Dockerfile
│   └── frontend/                    # Angular + nginx.conf + Dockerfile
└── helm/microservices/
    ├── Chart.yaml
    ├── values.yaml                  # images, ports, replicas, resources, probes, Istio/mTLS
    └── templates/
        ├── backend-deployment.yaml
        ├── backend-service.yaml
        ├── frontend-deployment.yaml
        ├── frontend-service.yaml
        ├── peer-authentication.yaml # PeerAuthentication: mTLS mode (STRICT)
        ├── destination-rule.yaml    # ISTIO_MUTUAL for traffic to the backend
        └── NOTES.txt
```

## Prerequisites

Docker, `kubectl`, `helm` (v3), `minikube`, and optionally `istioctl`.

## 1. Start Minikube

Istio needs at least 6 GB of RAM and 3 CPUs:

```bash
minikube start --memory=6144 --cpus=3
kubectl get nodes
```

## 2. Build the images and load them into Minikube

```bash
docker build -t backend-image:1.0  ./services/backend
docker build -t frontend-image:1.0 ./services/frontend

minikube image load backend-image:1.0
minikube image load frontend-image:1.0
minikube image ls | grep -E "backend-image|frontend-image"
```

## 3. Install Istio with Helm

```bash
helm repo add istio https://istio-release.storage.googleapis.com/charts
helm repo update

kubectl create namespace istio-system
helm install istio-base istio/base -n istio-system --set defaultRevision=default
helm install istiod istio/istiod -n istio-system --wait

kubectl get pods -n istio-system
```

## 4. Enable automatic sidecar injection

```bash
kubectl create namespace microservices
kubectl label namespace microservices istio-injection=enabled
kubectl get namespace microservices --show-labels
```

## 5. Deploy the Helm chart

```bash
helm lint helm/microservices
helm install microservices helm/microservices -n microservices

kubectl get pods,svc -n microservices
```

Each pod should show **`2/2` READY**: the app container plus the `istio-proxy` sidecar.

Open the app:

```bash
kubectl port-forward -n microservices svc/frontend-service 4200:80
# http://localhost:4200
```

## 6. Strict mTLS

The chart creates:

- **`PeerAuthentication`** (`mode: STRICT`): pods in the namespace accept only mTLS traffic.
- **`DestinationRule`** (`ISTIO_MUTUAL`): the frontend's sidecar always calls the backend over mTLS.

```bash
kubectl get peerauthentication,destinationrule -n microservices
```

Change the mode through values:

```bash
helm upgrade microservices helm/microservices -n microservices --set istio.mtls.mode=PERMISSIVE
helm upgrade microservices helm/microservices -n microservices --set istio.mtls.mode=STRICT
```

## 7. Verify mTLS

**Inside the mesh it works** (frontend → backend, encrypted by the sidecars):

```bash
kubectl exec -n microservices deploy/frontend -c frontend -- wget -qO- http://backend:3000/health
```

**Plain-text traffic from outside the mesh is rejected:**

```bash
kubectl create namespace legacy                      # no injection label, so no sidecar
kubectl run curl -n legacy --image=curlimages/curl --restart=Never --command -- sleep 3600
kubectl wait -n legacy --for=condition=Ready pod/curl

kubectl exec -n legacy curl -- curl -sS -m 5 http://backend.microservices:3000/health
# STRICT     → "Connection reset by peer" (rejected)
# PERMISSIVE → returns the health JSON
```

**Check the workload certificates** (requires `istioctl`):

```bash
istioctl proxy-config secret deploy/backend -n microservices
```

## Configuration (`values.yaml`)

| Key | Default | Description |
|---|---|---|
| `backend.image.repository` / `.tag` | `backend-image` / `1.0` | Backend image |
| `frontend.image.repository` / `.tag` | `frontend-image` / `1.0` | Frontend image |
| `*.replicaCount` | `1` | Pods per service |
| `backend.port` / `frontend.port` | `3000` / `8080` | Container ports |
| `frontend.service.port` | `80` | Frontend Service port |
| `*.resources` | 100m / 128Mi request | CPU and memory |
| `*.healthCheck.path` | `/health` | Readiness and liveness probe path |
| `istio.enabled` | `true` | Adds the sidecar-injection label to pods |
| `istio.mtls.mode` | `STRICT` | `STRICT` or `PERMISSIVE` |

## Clean Up

```bash
helm uninstall microservices -n microservices
kubectl delete namespace microservices legacy
helm uninstall istiod istio-base -n istio-system
minikube delete
```

## Troubleshooting

| Problem | Fix |
|---|---|
| `ErrImagePull` / `ImagePullBackOff` | The image isn't loaded into Minikube. Re-run step 2 and keep `pullPolicy: IfNotPresent` |
| Pods `1/1` instead of `2/2` | Label the namespace (step 4), then run `kubectl rollout restart deploy -n microservices` |
| Frontend `CrashLoopBackOff`: `host not found in upstream "backend"` | The backend Service must be named exactly `backend` |
| `no matches for kind "PeerAuthentication"` | Install Istio (step 3) before the chart |
| Istio pods `Pending` | Not enough resources: restart Minikube with `--memory=6144 --cpus=3` |


---

# Week 3 — Kong API Gateway + CI/CD with GitHub Actions

Builds on Week 2 (NestJS + Angular on Minikube, Helm chart, Istio strict mTLS) and adds:

- **Kong API Gateway** in front of the cluster, with routing rules for the frontend and the API
- **Rate limiting** (5 requests/minute) and **API key auth** on the API route
- **GitHub Actions CI**: lint + tests + build, then build and push Docker images to GHCR
- **Image tags based on Git commit SHAs**

```text
                                   ┌──────────── namespace: microservices (Istio STRICT mTLS) ─────────────┐
Client ─► :8080 ─► Kong gateway ──►│  /       → frontend-service:80 → [nginx + istio-proxy]                │
          (namespace kong,     mTLS│  /api/*  → backend:3000         → [nestjs + istio-proxy]               │
           with istio-proxy)       │            (key-auth + rate-limit 5/min, /api prefix stripped)         │
                                   └────────────────────────────────────────────────────────────────────────┘
```

## What's new compared with Week 2

| File | Purpose |
|---|---|
| `helm/microservices/templates/kong-ingress.yaml` | Two Kong routes: `/` → frontend (public), `/api` → backend (protected) |
| `helm/microservices/templates/kong-plugins.yaml` | `KongPlugin`s: `rate-limiting` (5/min) and `key-auth` |
| `helm/microservices/templates/*-service.yaml` | `ingress.kubernetes.io/service-upstream: "true"` so Kong calls the Service and Istio can apply mTLS |
| `helm/microservices/values.yaml` | New `kong:` section (paths, limit, toggles) |
| `kong/consumer.yaml` | `KongConsumer` + API key Secret (kept out of the chart) |
| `kong/test-gateway.sh` | Script that tests routing, auth and the rate limit |
| `services/*/eslint.config.mjs` | ESLint (typescript-eslint) for both services |
| `services/backend/src/app.controller.spec.ts` | Jest unit tests for `/health` and `/info` |
| `../.github/workflows/ci.yml` | CI pipeline (must live at the **repo root**) |

> Week 1/2 had `services/backend/.github/workflows/build.yaml`. GitHub only runs workflows from
> `.github/workflows/` at the **root of the repository**, so that file never ran. The new pipeline is at
> the root.

---

## Part A — Kong API Gateway

### 1. Start the Week 2 environment

Follow Week 2 steps 1–4 from this folder (`Week3/`): start Minikube, build and load the images, install Istio,
create and label the `microservices` namespace.

```bash
minikube start --memory=6144 --cpus=3
docker build -t backend-image:1.0  ./services/backend
docker build -t frontend-image:1.0 ./services/frontend
minikube image load backend-image:1.0
minikube image load frontend-image:1.0
```

### 2. Install Kong (with an Istio sidecar)

The `microservices` namespace only accepts mTLS (`STRICT`). Kong must be in the mesh, otherwise its
plain-HTTP calls are rejected with `connection reset` / `502`. Label the namespace **before** installing:

```bash
kubectl create namespace kong
kubectl label namespace kong istio-injection=enabled

helm repo add kong https://charts.konghq.com
helm repo update
helm install kong kong/ingress -n kong --wait

kubectl get pods -n kong      # each pod should be 2/2 (kong + istio-proxy)
```

### 3. Deploy the chart (now with Kong routes and plugins)

```bash
helm lint helm/microservices
helm upgrade --install microservices helm/microservices -n microservices
kubectl apply -f kong/consumer.yaml

kubectl get ingress,kongplugins,kongconsumers -n microservices
```

### 4. Open the gateway

```bash
kubectl port-forward -n kong svc/kong-gateway-proxy 8080:80
```

- UI through Kong: http://localhost:8080
- Protected API: `curl -H "apikey: my-secret-key-123" http://localhost:8080/api/health`

### 5. Test auth and rate limiting

In a second terminal:

```bash
./kong/test-gateway.sh
```

Expected:

| Test | Result |
|---|---|
| `GET /` | `200` (frontend HTML) |
| `GET /api/health` without key / wrong key | `401` |
| `GET /api/health` with key | `200` + backend JSON |
| 7 requests in a row with key | `200` ×5, then `429 Too Many Requests` |
| Response headers | `X-RateLimit-Limit-Minute: 5`, `X-RateLimit-Remaining-Minute: …` |

Manual versions:

```bash
curl -i http://localhost:8080/api/health                                    # 401
curl -i -H "apikey: my-secret-key-123" http://localhost:8080/api/health     # 200
for i in $(seq 1 7); do curl -s -o /dev/null -w "$i -> %{http_code}\n" -H "apikey: my-secret-key-123" http://localhost:8080/api/health; done
```

> The dashboard page calls `/api/*` from the browser without a key, so through Kong its **backend card shows
> "Unavailable"**. That's expected: the API is protected. To compare, run
> `helm upgrade microservices helm/microservices -n microservices --set kong.api.keyAuth.enabled=false`.

Change the limit without editing files:

```bash
helm upgrade microservices helm/microservices -n microservices --set kong.api.rateLimit.minute=10
```

---

## Part B — CI pipeline (GitHub Actions)

`.github/workflows/ci.yml` (repo root) runs on every push to `master` that touches `Week3/services/**`
(and can be started manually from the Actions tab).

| Job | Steps |
|---|---|
| `lint-test` (backend, frontend) | `npm ci` → `npm run lint` → backend `npm test` / frontend `npm run typecheck` → `npm run build` |
| `build-push` (backend, frontend) | Runs only if `lint-test` passes. Logs in to GHCR with `GITHUB_TOKEN`, builds the Dockerfile and pushes the tags |

Run the same checks locally:

```bash
cd services/backend  && npm ci && npm run lint && npm test && npm run build
cd services/frontend && npm ci && npm run lint && npm run typecheck && npm run build
```

### Image tagging strategy

Images: `ghcr.io/doaaabdelwahed/devops-internship-backend` and `…-frontend`.

| Tag | Example | Use |
|---|---|---|
| `sha-<short>` | `sha-3f9c2ab` | Deploy with this: immutable and readable |
| `<full sha>` | `3f9c2ab7e1d0…` | Exact link to the commit |
| `latest` | `latest` | Moving pointer to the newest `master` build. Don't deploy with it |

Every image maps to exactly one commit, so you always know what is running, and rollback means redeploying
an older `sha-` tag.

### Verify the pipeline

1. Push to `master` and open **Actions**: all 4 jobs should be green; the run summary lists the pushed tags.
2. Open your GitHub profile → **Packages**: both images, tagged `sha-…`, full SHA and `latest`.
3. Check the tag matches the commit:
   ```bash
   git rev-parse --short HEAD      # e.g. 3f9c2ab → tag sha-3f9c2ab
   docker pull ghcr.io/doaaabdelwahed/devops-internship-backend:sha-3f9c2ab
   ```
4. Negative test: add an unused variable (e.g. `const x = 1;`) to `app.controller.ts`, push, and confirm
   `Lint` fails and nothing is pushed. Revert it afterwards.

> New GHCR packages are **private**. To pull without `docker login ghcr.io`, open the package →
> **Package settings** → **Change visibility** → Public.

### Optional: deploy the CI image instead of the local one

After making the packages public:

```bash
helm upgrade microservices helm/microservices -n microservices \
  --set backend.image.repository=ghcr.io/doaaabdelwahed/devops-internship-backend \
  --set backend.image.tag=sha-3f9c2ab \
  --set frontend.image.repository=ghcr.io/doaaabdelwahed/devops-internship-frontend \
  --set frontend.image.tag=sha-3f9c2ab
```

---

## Troubleshooting

| Problem | Fix |
|---|---|
| Kong returns `502` / `upstream connect error … connection reset` | Kong isn't in the mesh. `kubectl label ns kong istio-injection=enabled` then `kubectl rollout restart deploy -n kong` (pods must be 2/2) |
| Kong returns `404 no Route matched` | Check `kubectl get ingress -n microservices` (class must be `kong`) and `kubectl logs -n kong deploy/kong-controller` |
| `no matches for kind "KongPlugin"` | Install Kong (step 2) before the chart |
| `401` even with the key | Apply `kong/consumer.yaml`; the Secret needs the label `konghq.com/credential: key-auth` |
| Never get `429` | You may have waited past the 1-minute window. Send the requests back-to-back |
| Workflow doesn't start | It must be at `<repo root>/.github/workflows/ci.yml`, and the push must touch `Week3/services/**` (or use **Run workflow**) |
| `denied: permission_denied` on push | Repo **Settings → Actions → General → Workflow permissions** → *Read and write* |
| `npm ci` fails in CI | Commit the updated `package-lock.json` files |

## Clean up

```bash
helm uninstall microservices -n microservices
helm uninstall kong -n kong
kubectl delete namespace microservices kong
helm uninstall istiod istio-base -n istio-system
minikube delete
```
------
# Week 4 — GitOps with ArgoCD

Builds on Week 3 (NestJS + Angular on Minikube, Helm, Istio strict mTLS, Kong gateway, GitHub Actions CI) and adds:

- **ArgoCD** watching this Git repository and deploying the Helm chart automatically
- **Auto-sync** with prune and self-heal: Git is the single source of truth
- **CI → CD hand-off**: CI builds images, then writes the new `sha-` tag into Git; ArgoCD deploys it
- **Slack notifications** when a sync fails or the app becomes degraded


```text
 Developer ──git push──► GitHub repo ◄─────────────── commit new tag (CI bot) ─┐
                             │                                                  │
                             ▼                                                  │
                   GitHub Actions CI:  lint/test ─► build & push ─► update-manifests
                                                        │
                                                        ▼
                                                  GHCR (images: sha-xxxxxxx)
                                                        ▲ pull
 ArgoCD (in cluster) ──polls repo every 60s──► sees new commit ──► helm template ──► kubectl apply
        │                                                                              │
        └── notifications ──► Slack (sync failed / degraded)            namespace microservices
                                                                          frontend + backend
```

### How a change flows

| # | What happens | Where |
|---|---|---|
| 1 | You push a code change under `Week4/services/` | Git |
| 2 | CI lints, tests and builds both services | GitHub Actions `lint-test` |
| 3 | CI builds Docker images and pushes `sha-<commit>` + `latest` to GHCR | `build-push` |
| 4 | CI commits the new tag into `Week4/helm/microservices/values.yaml` | `update-manifests` |
| 5 | ArgoCD notices the new commit (polls every 60s) | `argocd-application-controller` |
| 6 | ArgoCD renders the Helm chart and applies the diff | cluster |
| 7 | Kubernetes pulls the new image from GHCR and rolls out new pods | `microservices` namespace |
| — | If a sync fails, a message goes to Slack | `argocd-notifications-controller` |

Manifest-only changes (replicas, limits, Kong rate limit) skip steps 2–4: push the change to `values.yaml` and ArgoCD applies it directly.

**Why push the tag into Git instead of `kubectl set image`?** In GitOps, the cluster is never changed by hand or by CI. Git describes the desired state, and ArgoCD makes the cluster match it. Every deployment is a commit, so you get history, review and rollback (`git revert`) for free.

## What's new compared with Week 3

| File | Purpose |
|---|---|
| `argocd/application.yaml` | ArgoCD `Application`: repo, path, auto-sync (prune + self-heal), namespace labels, Slack subscriptions |
| `argocd/argocd-cm-patch.yaml` | Poll Git every 60s instead of the ~3 min default |
| `argocd/notifications-cm.yaml` | Slack webhook service, message templates and triggers |
| `argocd/measure-sync.sh` | Measures time from push to "Synced + Healthy" |
| `helm/microservices/values.yaml` | Images now come from GHCR. The tag is written by CI |
| `../.github/workflows/ci.yml` | Now builds `Week4/services` and has a new `update-manifests` job |

## Prerequisites

- The Week 3 setup: Minikube, Istio, Kong (steps 1–6 of the Week 3 README)
- GHCR packages `devops-internship-backend` and `devops-internship-frontend` set to **Public**
- Repo **Settings → Actions → General → Workflow permissions: Read and write** (CI pushes the tag commit)

Recommended: give Minikube 8 GB because ArgoCD adds about 1 GB:
`minikube start --memory=8192 --cpus=4`

---

## Step-by-step

### 1. Push Week 4 and let CI build the first images

```bash
git add Week4 .github
git commit -m "Week 4: ArgoCD GitOps"
git push origin master
```

Wait for the run in **Actions** (3 stages: lint-test → build-push → update-manifests). Then pull the bot commit:

```bash
git pull
```

`Week4/helm/microservices/values.yaml` now has `tag: sha-xxxxxxx`.

### 2. Remove the Week 3 Helm release

From now on ArgoCD owns the app, so Helm must not manage it too:

```bash
helm uninstall microservices -n microservices
kubectl get all -n microservices      # should be empty (the Kong consumer stays, that's fine)
```

### 3. Install ArgoCD

```bash
kubectl create namespace argocd
kubectl apply -n argocd --server-side --force-conflicts -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml
kubectl get pods -n argocd -w        # wait until all are Running (1/1)
```

> Don't label `argocd` with `istio-injection`. ArgoCD doesn't need to be in the mesh.

### 4. Poll Git every 60 seconds

```bash
kubectl patch configmap argocd-cm -n argocd --patch-file Week4/argocd/argocd-cm-patch.yaml
kubectl rollout restart statefulset argocd-application-controller -n argocd
```

### 5. Open the ArgoCD UI

```bash
kubectl port-forward svc/argocd-server -n argocd 8081:443
```

Open https://localhost:8081 and accept the self-signed certificate warning. User `admin`. Password (Git Bash):

```bash
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d; echo
```

### 6. Create the Application

```bash
kubectl apply -f Week4/argocd/application.yaml
kubectl get application -n argocd
```

In the UI, `microservices` should go **OutOfSync → Syncing → Synced / Healthy**, and the tree shows the Deployments, Services, Ingresses, KongPlugins, PeerAuthentication and DestinationRule.

```bash
kubectl get pods -n microservices     # 2/2 each, image ghcr.io/...:sha-xxxxxxx
kubectl apply -f Week4/kong/consumer.yaml   # API key Secret: kept out of Git on purpose
```

> If the repo is **private**, ArgoCD can't read it. Either make it public, or add it in **Settings → Repositories → Connect repo** with a GitHub personal access token.

### 7. Test the GitOps flow (manifest change) and measure sync time

Change `replicaCount` for the frontend from `1` to `2` in `Week4/helm/microservices/values.yaml`, then:

```bash
git add Week4/helm/microservices/values.yaml
git commit -m "gitops test: frontend replicas 1 -> 2"
git push origin master
./Week4/argocd/measure-sync.sh       # Git Bash, run right after the push
```

Watch the UI: a new frontend pod appears without any `kubectl`/`helm` command. Record the results:

| Test | Change | Commit | Push → Synced + Healthy |
|---|---|---|---|
| Manifest change | frontend replicas 1 → 2 | `_______` | ___ s |
| Manifest change | frontend replicas 2 → 1 | `_______` | ___ s |
| Code change (full CI → CD) | edit `/info` in backend | `_______` | ___ s (CI) + ___ s (ArgoCD) |
| Self-heal | `kubectl scale deploy/frontend --replicas=5 -n microservices` | — | reverted in ___ s |

Expected: about 60–90 s for manifest changes (poll interval + rollout). Without step 4 it's up to ~3–4 min. Click **Refresh** in the UI to sync immediately.

**Self-heal test.** Change the cluster by hand and watch ArgoCD undo it:

```bash
kubectl scale deploy/frontend -n microservices --replicas=5
kubectl get pods -n microservices -w     # extra pods are terminated, back to the Git value
```

### 8. Test the full CI → CD flow (code change)

Edit `Week4/services/backend/src/app.controller.ts`, e.g. add `version: '1.1.0'` to `getInfo()`. Then push:

```bash
git add Week4/services
git commit -m "feat(backend): add version to /info"
git push origin master
```

1. **Actions**: `lint-test` → `build-push` → `update-manifests` (bot commit `ci: deploy images sha-xxxxxxx [skip ci]`)
2. **GHCR**: new `sha-xxxxxxx` tag
3. **ArgoCD**: syncs the bot commit, and the backend pod restarts with the new image
4. Verify:
   ```bash
   kubectl get deploy backend -n microservices -o jsonpath="{.spec.template.spec.containers[0].image}"
   curl -H "apikey: my-secret-key-123" http://localhost:8080/api/info     # shows version 1.1.0
   ```

### 9. Slack notifications for sync failures

1. In Slack, create an app (https://api.slack.com/apps → **Create New App → From scratch**), turn on **Incoming Webhooks** → **Add New Webhook to Workspace** → choose a channel → copy the URL (`https://hooks.slack.com/services/...`).
   No Slack? Use a free URL from https://webhook.site to see the JSON that ArgoCD sends.
2. Store the URL in a Secret (not in Git):
   ```bash
   kubectl create secret generic argocd-notifications-secret -n argocd \
     --from-literal=slack-webhook-url=https://hooks.slack.com/services/XXX/YYY/ZZZ \
     --dry-run=client -o yaml | kubectl apply -f -
   ```
3. Apply the templates and triggers:
   ```bash
   kubectl apply -f Week4/argocd/notifications-cm.yaml
   kubectl rollout restart deploy argocd-notifications-controller -n argocd
   ```
   The `Application` is already subscribed through its annotations (`subscribe.on-sync-failed.slack`).
4. **Test a failure.** Break the chart on purpose: in `values.yaml` set the backend `pullPolicy: Sometimes` (not a valid value), then commit and push. Kubernetes rejects the Deployment (`Unsupported value: "Sometimes"`), the sync goes to **Failed** after its retries, and a red message arrives in Slack. Revert:
   ```bash
   git revert HEAD --no-edit && git push origin master
   ```
5. Debug if nothing arrives:
   ```bash
   kubectl logs -n argocd deploy/argocd-notifications-controller --tail=50
   ```

---

## Rollback

GitOps rollback is a Git operation:

```bash
git log --oneline -- Week4/helm/microservices/values.yaml
git revert <commit-of-the-bad-tag> && git push origin master
```

ArgoCD deploys the previous `sha-` tag within about a minute. The UI also offers **History and Rollback**, but auto-sync must be disabled for that, and Git stays the better option.

## Troubleshooting

| Problem | Fix |
|---|---|
| App `Unknown` / `repository not found` | Repo is private: make it public or connect it in Settings → Repositories |
| `ImagePullBackOff` on `ghcr.io/...` | GHCR package is private: Package settings → Change visibility → Public |
| `ImagePullBackOff` with tag `latest` right after install | Step 1 wasn't finished: wait for CI and `git pull`, or click **Refresh** in ArgoCD |
| Resources fail with "already exists / managed by Helm" | Step 2: `helm uninstall microservices -n microservices` |
| App stuck **Progressing** because of the Ingresses | Kong has no LoadBalancer IP on Minikube. Run `minikube tunnel` in a separate terminal |
| `update-manifests` fails with 403 | Repo Settings → Actions → General → Workflow permissions → Read and write |
| CI keeps re-triggering itself | It won't: the bot only changes `values.yaml` (outside the `paths` filter) and uses `[skip ci]` |
| Pods 1/2 after ArgoCD sync | Namespace lost its label: `kubectl label ns microservices istio-injection=enabled --overwrite` and restart the deployments |
| No Slack message | Check the Secret key name is `slack-webhook-url` and read the notifications-controller logs |

## Clean up

```bash
kubectl delete -f Week4/argocd/application.yaml   # also deletes the deployed app (finalizer)
kubectl delete namespace argocd
```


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

### 7. Generate load

```bash
kubectl apply -f Week5/load/load-generator.yaml
kubectl get pods -n microservices -l app=load-generator    # 5/5 (4 fortio containers + istio-proxy)
```

About 35 req/s: backend `/health` 15, `/info` 5, frontend `/` 10, and frontend `/api/info` 5 (goes nginx → backend). Wait 2–3 minutes so the graphs fill.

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