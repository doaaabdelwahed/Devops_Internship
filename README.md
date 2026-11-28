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
