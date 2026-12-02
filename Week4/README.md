# Week 4 — GitOps with ArgoCD

Builds on Week 3 (NestJS + Angular on Minikube, Helm, Istio strict mTLS, Kong gateway, GitHub Actions CI) and adds:

- **ArgoCD** watching this Git repository and deploying the Helm chart automatically
- **Auto-sync** with prune and self-heal: Git is the single source of truth
- **CI → CD hand-off**: CI builds images, then writes the new `sha-` tag into Git; ArgoCD deploys it
- **Slack notifications** when a sync fails or the app becomes degraded

## Architecture

```mermaid
flowchart LR
    dev([Developer]) -->|1. git push<br/>code change| repo[(GitHub repo<br/>Devops_Internship)]

    subgraph GHA[GitHub Actions - CI]
        lint[lint-test<br/>ESLint, Jest, build] --> build[build-push<br/>docker build]
        build --> upd[update-manifests<br/>yq: set tag = sha-xxxxxxx]
    end

    repo -->|2. triggers| lint
    build -->|3. push image<br/>sha-xxxxxxx, latest| ghcr[(GHCR<br/>container registry)]
    upd -->|4. commit values.yaml<br/>ci: deploy images ... skip ci| repo

    subgraph K8S[Minikube cluster]
        subgraph argocd[namespace: argocd]
            argo[ArgoCD<br/>application-controller]
            notif[notifications-controller]
        end
        subgraph ms[namespace: microservices - Istio STRICT mTLS]
            fe[frontend<br/>nginx + istio-proxy]
            be[backend<br/>nestjs + istio-proxy]
        end
        subgraph kongns[namespace: kong]
            kong[Kong gateway<br/>+ istio-proxy]
        end
    end

    argo -->|5. poll every 60s<br/>detect new commit| repo
    argo -->|6. helm template + apply| ms
    ms -->|7. pull image| ghcr
    notif -->|sync failed / degraded| slack([Slack channel])
    user([Client]) -->|:8080| kong --> fe
    kong -->|/api + API key + 5 req/min| be
```

Plain-text version:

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
