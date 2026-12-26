# Runbook — Microservices Alerts

On-call guide for the alerts in `helm/microservices/templates/prometheus-rules.yaml`.
Each alert in Slack has a **runbook** link that points to its section below.

| Alert | Severity | Fires when | Section |
|---|---|---|---|
| `HighLatency` | warning | p95 latency of a service > **500 ms** for **2 min** | [HighLatency](#highlatency) |
| `HighErrorRate` | critical | > **5 %** of a service's responses are 5xx for **2 min** (and traffic > 0.1 req/s) | [HighErrorRate](#higherrorrate) |
| `PodCrashLooping` | critical | a container restarted **3+ times in 10 min**, or is in `CrashLoopBackOff` | [PodCrashLooping](#podcrashlooping) |
| `ServiceDown` | critical | a Deployment has **0 available pods** for **1 min** | [ServiceDown](#servicedown) |
| `HighMemoryUsage` | warning | a container's memory > **90 %** of its limit for **5 min** | [HighMemoryUsage](#highmemoryusage) |
| `CanaryAborted` | warning | a new backend version failed its checks and was **stopped automatically** | [CanaryAborted](#canaryaborted) |
| `CanaryStuck` | warning | a canary has been paused for more than **10 min** | [CanaryStuck](#canarystuck) |

Thresholds live in `values.yaml` under `monitoring.alerts`. Change them in Git; ArgoCD applies the change.

The backend is an Argo Rollouts **`Rollout`**, not a Deployment. `kubectl get deploy` doesn't list it; use `kubectl get rollout -n microservices` or `kubectl argo rollouts get rollout backend -n microservices`. The frontend is still a Deployment.

---

## General response steps

Follow these steps for every alert, then use the alert's own section.

1. **Acknowledge** in the Slack thread ("looking") so nobody else starts the same work.
2. **Check scope.** Open Grafana → *Microservices → Microservices — Golden Signals*. Is it one service or all of them? When did it start?
3. **Check recent changes.** Most incidents follow a deployment.
   ```bash
   kubectl get application microservices -n argocd -o jsonpath='{.status.sync.revision}'; echo
   git log --oneline -5 -- Week6/
   ```
   If the alert started right after a sync, **roll back first, investigate later**: `git revert <commit> && git push` (ArgoCD deploys the previous version within about a minute).
4. **Fix or mitigate**, using the alert's section below.
5. **Confirm recovery.** The alert resolves in Slack (green "RESOLVED" message), and the dashboard returns to normal.
6. **Write it down.** Add a short note: what happened, cause, fix, follow-up.

Useful commands:

```bash
kubectl get pods -n microservices -o wide
kubectl describe pod -n microservices -l app=backend
kubectl argo rollouts get rollout backend -n microservices                 # stable and canary pods, weights, analysis
kubectl logs -n microservices -l app=backend -c backend --tail=100 --prefix
kubectl logs -n microservices <backend pod> -c backend --previous      # logs of the crashed container
kubectl logs -n microservices deploy/frontend -c istio-proxy --tail=50 # Envoy / mTLS errors
kubectl top pods -n microservices                                      # needs: minikube addons enable metrics-server
./Week6/load/chaos.sh status                                           # alerts as Alertmanager sees them
```

UIs (each in its own terminal):

```bash
kubectl port-forward -n monitoring svc/monitoring-grafana 3000:80                          # http://localhost:3000
kubectl port-forward -n monitoring svc/monitoring-kube-prometheus-prometheus 9090:9090     # http://localhost:9090/alerts
kubectl port-forward -n monitoring svc/monitoring-kube-prometheus-alertmanager 9093:9093   # http://localhost:9093
```

---

## HighLatency

**Meaning.** For one service (`destination_workload` label), 95 % of requests are slower than 500 ms. Users see a slow UI. Nothing is failing yet.

**Impact.** Medium. Slow pages, and possibly timeouts in clients that call the API.

**Diagnose**

1. Dashboard: *Latency p50 / p95 / p99 by service*. Is it one service or both?
   - **Only the frontend is slow, but the backend is not**: the problem is Nginx or the frontend pod.
   - **Both are slow**: the frontend proxies `/api/*` to the backend, so the backend is usually the cause.
2. Dashboard: *Backend p95 latency by route*. Find the slow route. One slow route points to a code problem in that handler. All routes slow points to resources.
3. Check resources:
   - *CPU usage* near the limit (500m)? The container is being throttled.
   - *Node.js event loop lag* above ~100 ms? Something is blocking the event loop (heavy synchronous code).
4. Check traffic: did *Request rate* jump at the same time? Then it's load, not a bug.

**Fix**

| Cause | Action |
|---|---|
| Traffic spike | Scale out: set `backend.replicaCount: 2` in `values.yaml`, commit and push |
| CPU throttling | Raise `backend.resources.limits.cpu` in `values.yaml` |
| Bad release | `git revert` the deploy commit and push |
| Slow route in code | Roll back now, then fix the handler and add a test |
| Chaos test (`/simulate/slow`) | Stop the test. The alert resolves about 2 minutes later |

**Resolved when** p95 < 500 ms on the dashboard, and Slack shows `RESOLVED`.

---

## HighErrorRate

**Meaning.** More than 5 % of requests to a service end in a **5xx** response, measured by the service's own Istio sidecar. 4xx responses (401 from Kong, 404, 429) are not counted. Those are client errors, not ours.

**Impact.** High. Users see errors, and the backend card on the dashboard page shows "Unavailable".

**Diagnose**

1. Dashboard: *Requests by response code*. Which code: 500, 502, 503 or 504?
   - **500**: the application threw an exception. Read the backend logs.
   - **502 / 503**: the upstream isn't reachable. Usually a pod is down or restarting (look for `PodCrashLooping` / `ServiceDown`), or an mTLS problem.
   - **504**: timeouts. See [HighLatency](#highlatency).
2. Dashboard: *Backend requests by route and status*. Which route returns 5xx?
3. Logs:
   ```bash
   kubectl logs -n microservices -l app=backend -c backend --tail=200 --prefix | grep -i error
   kubectl logs -n microservices deploy/frontend -c istio-proxy --tail=50   # look for "upstream connect error", "connection reset"
   ```
4. mTLS check. Errors right after a change to Istio or the namespace?
   ```bash
   kubectl get peerauthentication,destinationrule -n microservices
   kubectl get pods -n microservices        # every pod must be 2/2 (app + istio-proxy)
   ```
   A pod at `1/1` has no sidecar and is rejected under STRICT mTLS. Re-label the namespace and restart the pods (Week 4 troubleshooting).

**Fix**

| Cause | Action |
|---|---|
| Bad release | `git revert` the deploy commit and push. This is the fastest way back to a working version |
| Pod down / restarting | Follow [PodCrashLooping](#podcrashlooping) or [ServiceDown](#servicedown) |
| Missing sidecar | `kubectl label ns microservices istio-injection=enabled --overwrite` then `kubectl rollout restart deploy -n microservices` and `kubectl argo rollouts restart backend -n microservices` |
| Chaos test (`/simulate/error`) | Stop the test. The alert resolves about 2 minutes later |

**Resolved when** the 5xx rate is under 5 % and Slack shows `RESOLVED`.

---

## PodCrashLooping

**Meaning.** A container in `microservices` keeps exiting and Kubernetes keeps restarting it, with longer waits each time (`CrashLoopBackOff`). With a single replica, the service is down between restarts.

**Impact.** High. Usually comes with `HighErrorRate` (502/503) for the same service.

**Diagnose**

```bash
kubectl get pods -n microservices                               # RESTARTS column, STATUS CrashLoopBackOff
kubectl describe pod -n microservices <pod>                     # "Last State: Terminated", Reason and Exit Code
kubectl logs -n microservices <pod> -c <container> --previous   # what it printed before dying
```

| Exit code / reason | Likely cause |
|---|---|
| `OOMKilled` (137) | Memory limit too low or a memory leak. See [HighMemoryUsage](#highmemoryusage) |
| `Error` (1) | The app crashed: exception at startup, bad config or env var. Read `--previous` logs |
| `Completed` (0) | The process exited normally. The command is wrong for a long-running service |
| Liveness probe failed (in Events) | The app is alive but `/health` is too slow or wrong. Check `backend.healthCheck` |

**Fix**

- Caused by a new image: **roll back** with `git revert` on the CI bot commit (`ci: deploy images sha-…`) and push.
- `OOMKilled`: raise `resources.limits.memory` in `values.yaml`, then find the leak.
- Config error: fix the value in Git and push. Don't `kubectl edit`: ArgoCD self-heal will undo it.
- Chaos test (`/simulate/crash`): nothing to fix. The restart counter must leave the 10-minute window, so the alert resolves about 10 minutes after the last crash.

**Resolved when** the pod is `2/2 Running` with no new restarts for 10 minutes.

---

## ServiceDown

**Meaning.** A service (`backend` or `frontend`) has **zero** pods ready to serve traffic for at least one minute.

**Impact.** Critical. Full outage of that service. If it's the backend, the whole `/api` is down. If it's the frontend, the UI is down.

**Diagnose**

```bash
kubectl get rollout,deploy,rs,pods -n microservices
kubectl describe rollout/backend -n microservices      # or deploy/frontend
kubectl get events -n microservices --sort-by=.lastTimestamp | tail -20
kubectl get application microservices -n argocd    # Synced/Healthy? or OutOfSync/Degraded?
```

Common causes:

- **Replicas set to 0** (by hand, or in Git). Check `replicaCount` in `values.yaml`.
- **Pods can't start**: `ImagePullBackOff` (GHCR package private, or wrong tag), `Pending` (Minikube out of CPU or memory), or crashing (see [PodCrashLooping](#podcrashlooping)).
- **Readiness probe always failing**: pods are Running but `0/2` or `1/2` READY.

**Fix**

| Cause | Action |
|---|---|
| Replicas 0 by hand | `kubectl patch application microservices -n argocd --type merge -p '{"spec":{"syncPolicy":{"automated":{"selfHeal":true}}}}'`. ArgoCD restores the Git value |
| `ImagePullBackOff` | Make the GHCR package public, or check that the tag in `values.yaml` exists |
| `Pending` | `kubectl describe pod` → `Insufficient cpu/memory`: free resources, or restart Minikube with more memory |
| Bad release | `git revert` and push |

**Resolved when** `kubectl get rollout,deploy -n microservices` shows every service available, and Slack shows `RESOLVED`.

---

## HighMemoryUsage

**Meaning.** A container's working-set memory has been above 90 % of its limit (256 Mi) for 5 minutes. If it reaches 100 %, the kernel kills it (`OOMKilled`), and that leads to [PodCrashLooping](#podcrashlooping).

**Impact.** Low now, high soon.

**Diagnose**

1. Dashboard: *Memory working set vs. limit*. Is it growing steadily (a leak), or did it jump with traffic (load)?
2. Backend only: *Node.js heap used*. If the heap keeps growing while traffic is flat, there's a leak in the application.

**Fix**

- Short term: raise `resources.limits.memory` in `values.yaml` (e.g. `384Mi`), or restart the pod to buy time: `kubectl argo rollouts restart backend -n microservices` (frontend: `kubectl rollout restart deploy/frontend -n microservices`).
- Long term: find the leak. Take a heap snapshot locally (`node --inspect`), and look for caches or arrays that never shrink.

**Resolved when** memory stays below 90 % of the limit.

---

## CanaryAborted

**Meaning.** A new backend version got part of the traffic, failed its checks (errors, latency, or the pod never became Ready), and Argo Rollouts sent all traffic back to the old version.

**Impact.** Low. Users are on the old version. A few requests failed while the canary was running. But Git still asks for the bad version, and new releases wait until that's fixed.

**Diagnose**

```bash
kubectl argo rollouts get rollout backend -n microservices     # message, and the failed AnalysisRun
kubectl describe analysisrun -n microservices <name>           # measured values
```

| `phase` in the alert / message | Cause |
|---|---|
| `Abort`, metric `error-rate` or `latency-p95` *Failed* | The new version is bad. Grafana, row *Canary release*, shows how bad |
| `Abort`, metric *Error* | Prometheus wasn't reachable. The version itself may be fine: fix Prometheus, then `kubectl argo rollouts retry rollout backend -n microservices` |
| `Abort` or `Timeout`, no AnalysisRun | The canary pod never became Ready: `kubectl get events -n microservices --sort-by=.lastTimestamp` |
| `InvalidSpec` | The Rollout itself is wrong. The message says which field |

**Fix.** `git revert` the release and push. Full procedure: [CANARY.md](CANARY.md#rollback-procedure).

**Resolved when** the rollout is `Healthy` again, and Slack shows `RESOLVED`.

---

## CanaryStuck

**Meaning.** A canary has been paused for longer than any normal step. Usually the analysis was *Inconclusive*: the canary got too few requests to be judged, so nothing continues without a decision.

**Impact.** Low. Both versions are running, and the canary keeps its share of the traffic.

**Fix**

1. Is there traffic? `./Week6/load/canary-demo.sh split`. If not: `kubectl apply -f Week6/load/load-generator.yaml`.
2. Decide:
   ```bash
   kubectl argo rollouts promote backend -n microservices   # continue, the checks start again
   kubectl argo rollouts abort backend -n microservices     # back to stable, then git revert
   ```

**Resolved when** the rollout is `Healthy`.

---

## Testing the alerts

Each alert was triggered on purpose with `Week6/load/chaos.sh` while the load generator was running:

```bash
kubectl apply -f Week6/load/load-generator.yaml   # background traffic, ~35 req/s
./Week6/load/chaos.sh errors     # → HighErrorRate
./Week6/load/chaos.sh latency    # → HighLatency
./Week6/load/chaos.sh crash      # → PodCrashLooping
./Week6/load/chaos.sh down       # → ServiceDown (pauses ArgoCD self-heal while it runs)
./Week6/load/chaos.sh status     # what Alertmanager has right now
```

`CanaryAborted` is tested with a bad release instead: [CANARY.md](CANARY.md#test-the-automated-rollback).

An alert goes through three states: **inactive → pending** (condition true, waiting for `for:`) → **firing** (sent to Alertmanager). Alertmanager waits `group_wait` (30 s) and then posts to Slack. When the condition clears, Slack gets a `RESOLVED` message.

Test log. Fill in after each run:

| Date | Alert | Trigger | Pending at | Firing at | Slack received | Resolved at | Notes |
|---|---|---|---|---|---|---|---|
| | HighErrorRate | `chaos.sh errors` | | | | | |
| | HighLatency | `chaos.sh latency` | | | | | |
| | PodCrashLooping | `chaos.sh crash` | | | | | |
| | ServiceDown | `chaos.sh down` | | | | | |
| | CanaryAborted | `canary-demo.sh errors` + push | | | | | |
