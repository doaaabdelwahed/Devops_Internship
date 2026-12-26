# Canary releases and rollback

How the backend is released, how a bad version is stopped automatically, and what you do afterwards.

## How it works

The backend is an Argo Rollouts `Rollout` instead of a `Deployment`. Every change of its pod template (new image tag, new env var) starts a canary:

| Step | Canary traffic | Time | What happens |
|---|---|---|---|
| 0–1 | 10 % | 60 s | Warm-up: collect one minute of metrics |
| 2 | 10 % | 60 s | **Analysis starts** and runs until the end |
| 3–4 | 25 % | 90 s | |
| 5–6 | 50 % | 90 s | |
| end | 100 % | | The canary becomes the new stable version, the old pod is removed |

A good release takes about 5 minutes. A bad one is stopped while it still has only 10 % of the traffic, about 1 min 40 s after it received its first requests.

```mermaid
stateDiagram-v2
    [*] --> Stable
    Stable --> Canary10: new version in Git
    Canary10 --> Canary25: checks pass
    Canary25 --> Canary50: checks pass
    Canary50 --> Stable: 100 %, new version is stable
    Canary10 --> Aborted: checks fail
    Canary25 --> Aborted: checks fail
    Canary50 --> Aborted: checks fail
    Canary10 --> Waiting: too little traffic
    Waiting --> Canary10: promote
    Waiting --> Aborted: abort
    Aborted --> Stable: git revert
```

**Who does what**

- **Argo Rollouts** starts the canary pod, and writes the weights into the Istio `VirtualService`.
- **Istio** splits the requests in the sidecar of the *caller*. So Kong, the frontend and the load generator all get the same split, and none of them had to change. The split doesn't depend on the number of pods: one canary pod can get exactly 10 %.
- **Prometheus** has the measurements.
- **ArgoCD** deploys the new version from Git. It ignores the two weights, because they change during a rollout while Git always says 100/0.

## The checks

Every 20 s, for the canary only (`templates/analysis-template.yaml`):

| Metric | Healthy | Otherwise |
|---|---|---|
| `error-rate`: 5xx answers and failed connections | ≤ 5 % | 3 bad measurements → **abort** |
| `latency-p95` | ≤ 500 ms | 3 bad measurements → **abort** |
| `traffic` | ≥ 0.2 req/s | *Inconclusive* → **pause**, a person decides |

- **Why the traffic check?** A canary without requests has no errors. Without this check it would look perfect and go to 100 % untested.
- **Measured by the caller** (`reporter="source"`). That also counts requests that never reached the canary, for example because its pod just crashed.
- **Prometheus not reachable?** After 5 failed queries in a row the analysis ends with *Error*, and the canary is aborted. No data is never treated as good news.
- **Pod never becomes Ready** (wrong image, crash at startup)? It gets no traffic, and the rollout is aborted after 5 minutes.

---

## Rollback procedure

### 1. Automatic: nothing to do

When a check fails, Argo Rollouts:

1. sets the canary weight to 0, so all requests go to the old version, which never stopped running,
2. marks the rollout `Degraded`, and removes the canary pod after 30 s.

Prometheus fires `CanaryAborted`, and the message arrives in Slack. **Users are safe at this point.**

### 2. Manual: make Git correct again

The cluster runs the old version, but Git still asks for the bad one. ArgoCD shows *Synced / Degraded* until this is fixed.

**a) Find the reason**

```bash
kubectl argo rollouts get rollout backend -n microservices     # which AnalysisRun failed (✖)
kubectl describe analysisrun -n microservices <name>           # the measured values
```

Then see Grafana → *Microservices — Golden Signals* → row *Canary release*. The canary pod is deleted after 30 s, so its logs are only available shortly after the abort.

**b) Revert**

```bash
git pull
git log --oneline -5 -- Week6/helm/microservices/values.yaml
git revert --no-edit <commit>
git push origin master
```

- Bad **configuration** in `values.yaml`: revert that commit.
- Bad **code**: revert the bot commit `ci: deploy images sha-... [skip ci]` first. That brings back the old image tag without waiting for CI. Then revert or fix the code commit. CI builds a new image, and it gets its own canary.

Git now asks for the version that's already running, so there's no new canary. The rollout is `Healthy` as soon as ArgoCD syncs (about a minute).

**c) Confirm**

```bash
./Week6/scripts/e2e-test.sh verify
```

### 3. A bad version that passed the canary

Some problems only show later. The canary is finished, so nothing is automatic anymore. Use the same `git revert`. If you go back to one of the last 2 versions, Argo Rollouts skips the canary steps (`rollbackWindow`) and switches as soon as the pod is Ready.

### Commands for a running canary

| Goal | Command (add `-n microservices`) |
|---|---|
| Watch | `kubectl argo rollouts get rollout backend --watch` |
| Stop it now, back to stable | `kubectl argo rollouts abort backend` |
| Continue after a pause | `kubectl argo rollouts promote backend` |
| Go to 100 % **without checks** | `kubectl argo rollouts promote backend --full` |
| Try an aborted version again | `kubectl argo rollouts retry rollout backend` |

Don't use `kubectl argo rollouts undo` or `set image`: ArgoCD would change it back to what Git says.

---

## Test the automated rollback

`backend.fault` in `values.yaml` turns the next release into a bad one. `/health` keeps working, so Kubernetes thinks the pod is fine, and only the metrics show the problem. That's exactly the case a normal rolling update misses.

You need the load generator, and an image that CI built from `Week6/`.

1. Release a version where half of the `/info` requests fail:
   ```bash
   ./Week6/load/canary-demo.sh errors
   git add Week6/helm/microservices/values.yaml && git commit -m "test: bad backend release (errors)" && git push origin master
   ```
2. Watch it, in two terminals:
   ```bash
   kubectl argo rollouts get rollout backend -n microservices --watch
   ./Week6/load/canary-demo.sh watch
   ```
3. Expected: the weight goes to 10 %, `error-rate` shows about 20 (percent), and after the third measurement the rollout is `Degraded` with weight 0. `CanaryAborted` arrives in Slack.
4. While the canary runs, `./Week6/load/canary-demo.sh split` shows that only `backend-canary` fails. For all requests together the error rate is only about 2 %, so the `HighErrorRate` alert stays quiet.
5. Finish the rollback:
   ```bash
   git revert --no-edit HEAD && git push origin master
   ```

The same with a slow release: `./Week6/load/canary-demo.sh latency`.

## Limits

- Only the **backend** has a canary. The frontend is static files behind Nginx, and a normal rolling update with a readiness probe is enough there.
- CI gives both images the same tag, so a push updates both services. An aborted backend canary doesn't roll back the frontend. The `git revert` does.
- Database changes aren't covered (this project has no database). Both versions run at the same time, so a schema change would have to work with both.
