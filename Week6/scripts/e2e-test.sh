#!/usr/bin/env bash
# End-to-end test: push -> CI builds -> ArgoCD deploys -> canary -> Kong routes -> Prometheus monitors.
#
# Usage (Git Bash / Linux / macOS, from the repo root):
#   ./Week6/scripts/e2e-test.sh            # right after "git push" of a change in Week6/services/:
#                                          # follows that commit through the whole pipeline (~10-15 min)
#   ./Week6/scripts/e2e-test.sh verify     # only checks what is running now (~1 min)
#
# Exit code 0 = everything passed. Optional: GITHUB_TOKEN (private repo, or GitHub API rate limit).
set -uo pipefail
export MSYS_NO_PATHCONV=1
cd "$(dirname "$0")/../.."
MODE=${1:-full}
NS=microservices
VALUES=Week6/helm/microservices/values.yaml
KEY=${KEY:-my-secret-key-123}
PORT=${PORT:-18080}
GW=http://localhost:$PORT
START=$(date +%s)
PASS=0; FAIL=0; PF_PID=""

ok()   { PASS=$((PASS + 1)); echo "  PASS  $*"; }
bad()  { FAIL=$((FAIL + 1)); echo "  FAIL  $*"; }
step() { echo; echo "[$(( $(date +%s) - START ))s] $*"; }
check() { if [ "$2" = "$3" ]; then ok "$1: $2"; else bad "$1: got '$2', expected '$3'"; fi; }
finish() {
  [ -n "$PF_PID" ] && kill "$PF_PID" 2>/dev/null
  echo; echo "Result: $PASS passed, $FAIL failed ($(( $(date +%s) - START ))s)"
  [ "$FAIL" -eq 0 ]; exit
}
app() { kubectl get application microservices -n argocd -o jsonpath="{$1}" 2>/dev/null; }
rollout() { kubectl get rollout backend -n "$NS" -o jsonpath="{$1}" 2>/dev/null; }
image() { kubectl get "$1" -n "$NS" -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null; }
prom() { # prints the value of a one-sample query, empty if there is no data
  kubectl exec -n monitoring prometheus-monitoring-kube-prometheus-prometheus-0 -c prometheus -- \
    promtool query instant http://localhost:9090 "$1" 2>/dev/null | sed -nE 's/.*=> ([^ ]+) @.*/\1/p' | head -1
}
positive() { # name value
  if awk -v v="${2:-0}" 'BEGIN { exit !(v + 0 > 0) }'; then ok "$1: $2"; else bad "$1: '${2:-no data}'"; fi
}
field() { grep -oE "\"$1\": ?\"[a-z_]+\"" | head -1 | cut -d'"' -f4; }   # first "name": "value" in JSON
git_tag() { git show "origin/master:$VALUES" | sed -nE 's/^ +tag: "?([^" ]+)"?.*/\1/p' | head -1; }

if [ "$MODE" = full ]; then
  SHA=$(git rev-parse HEAD); TAG="sha-${SHA:0:7}"
  REPO=$(git remote get-url origin | sed -E 's#^.*github\.com[:/]##; s#\.git$##')
  step "1. CI: waiting for GitHub Actions on $REPO@${SHA:0:7}"
  CONCLUSION=""
  for _ in $(seq 1 50); do          # up to ~25 min, 50 API calls (limit without a token: 60/hour)
    RUN=$(curl -s ${GITHUB_TOKEN:+-H "Authorization: Bearer $GITHUB_TOKEN"} \
      "https://api.github.com/repos/$REPO/actions/workflows/ci.yml/runs?head_sha=$SHA&per_page=1")
    STATUS=$(echo "$RUN" | field status)
    CONCLUSION=$(echo "$RUN" | field conclusion)
    echo "  $(date +%T) ${STATUS:-no run yet (is the commit pushed, and does it change Week6/services?)} $CONCLUSION"
    [ "$STATUS" = completed ] && break
    sleep 30
  done
  check "CI run" "$CONCLUSION" success
  [ "$CONCLUSION" = success ] || finish

  step "2. GitOps: CI wrote the new image tag to Git"
  git fetch -q origin master
  check "tag in $VALUES" "$(git_tag)" "$TAG"

  step "3. ArgoCD deploys it, Argo Rollouts shifts the traffic"
  LAST=""
  for _ in $(seq 1 240); do         # up to 20 min
    WEIGHT=$(kubectl get virtualservice backend -n "$NS" -o jsonpath='{.spec.http[0].route[1].weight}' 2>/dev/null)
    PHASE=$(rollout .status.phase)
    LINE="sync=$(app .status.sync.status) image=$(image rollout/backend | sed 's/.*://') canary=${WEIGHT:-0}% rollout=$PHASE"
    [ "$LINE" != "$LAST" ] && echo "  $(date +%T) $LINE"; LAST=$LINE
    # observedGeneration: ignore a status that still describes the previous release
    if [ "$(image rollout/backend | sed 's/.*://')" = "$TAG" ] &&
       [ "$(rollout .status.observedGeneration)" = "$(rollout .metadata.generation)" ]; then
      PHASE=$(rollout .status.phase)
      [ "$PHASE" = Degraded ] && { bad "canary aborted: $(rollout .status.message)"; finish; }
      [ "$PHASE" = Healthy ] && break
    fi
    sleep 5
  done
  check "rollout after the canary" "$(rollout .status.phase)" Healthy
fi

step "Cluster state"
git fetch -q origin master 2>/dev/null
check "ArgoCD sync"   "$(app .status.sync.status)" Synced
check "ArgoCD health" "$(app .status.health.status)" Healthy
check "ArgoCD revision = origin/master" "$(app .status.sync.revision | cut -c1-7)" "$(git rev-parse origin/master | cut -c1-7)"
EXPECTED=$(git_tag)
check "backend image"  "$(image rollout/backend | sed 's/.*://')" "$EXPECTED"
check "frontend image" "$(image deploy/frontend | sed 's/.*://')" "$EXPECTED"
check "backend rollout" "$(rollout .status.phase)" Healthy

step "Kong routes"
kubectl port-forward -n kong svc/kong-gateway-proxy "$PORT:80" >/dev/null 2>&1 &
PF_PID=$!
for _ in $(seq 1 20); do curl -s -o /dev/null "$GW/" && break; sleep 1; done
code() { curl -s -o /dev/null -m 10 -w '%{http_code}' "$@"; }
check "GET / (UI)"               "$(code "$GW/")" 200
check "GET /api/info without key" "$(code "$GW/api/info")" 401
INFO=$(curl -s -m 10 -H "apikey: $KEY" "$GW/api/info")
check "GET /api/info with key, release" "$(echo "$INFO" | sed -nE 's/.*"release":"([^"]+)".*/\1/p')" "$EXPECTED"

step "Prometheus monitors"
positive "sidecar targets up"      "$(prom 'sum(up{job="microservices/istio-sidecars"})')"
positive "Argo Rollouts target up" "$(prom 'sum(up{job="microservices/argo-rollouts"})')"
for svc in backend frontend; do
  positive "$svc requests/s" "$(prom "sum(rate(istio_requests_total{reporter=\"destination\",destination_workload=\"$svc\"}[2m]))")"
done
positive "requests/s seen through the traffic split" "$(prom 'sum(rate(istio_requests_total{reporter="source",destination_service_name=~"backend-(stable|canary)"}[2m]))')"
positive "Kong -> cluster requests"   "$(prom 'sum(istio_requests_total{reporter="source",source_workload_namespace="kong"})')"
FIRING=$(prom 'count(ALERTS{alertstate="firing",namespace="microservices"})')
check "firing alerts in $NS" "${FIRING:-0}" 0
finish
